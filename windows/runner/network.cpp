// Before windows.h, which brings an older version of this along.
#include <winsock2.h>
#include <ws2tcpip.h>

#include "network.h"

#include <iphlpapi.h>
#include <netlistmgr.h>
#include <wrl/client.h>

#include <map>

using Microsoft::WRL::ComPtr;

namespace network {

namespace {

std::string Narrow(const wchar_t* text) {
  const int length =
      ::WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
  if (length <= 1) {
    return std::string();
  }
  std::string narrow(length - 1, '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, text, -1, narrow.data(), length, nullptr,
                        nullptr);
  return narrow;
}

std::string Text(const GUID& id) {
  wchar_t text[40] = {};
  ::StringFromGUID2(id, text, 40);
  return Narrow(text);
}

// The address of each adapter that leads to a router. Tailscale and the networks of
// virtual machines have none.
std::map<std::string, std::pair<std::string, int>> Addresses() {
  std::map<std::string, std::pair<std::string, int>> found;
  ULONG size = 32 * 1024;
  std::vector<uint8_t> memory;
  ULONG error = ERROR_BUFFER_OVERFLOW;
  for (int i = 0; i < 3 && error == ERROR_BUFFER_OVERFLOW; i++) {
    memory.resize(size);
    error = ::GetAdaptersAddresses(
        AF_INET,
        GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_SKIP_ANYCAST |
            GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER,
        nullptr, reinterpret_cast<IP_ADAPTER_ADDRESSES*>(memory.data()), &size);
  }
  if (error != ERROR_SUCCESS) {
    return found;
  }
  for (auto* adapter = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(memory.data());
       adapter != nullptr; adapter = adapter->Next) {
    if (adapter->OperStatus != IfOperStatusUp ||
        adapter->FirstGatewayAddress == nullptr ||
        adapter->FirstUnicastAddress == nullptr) {
      continue;
    }
    const auto* first = adapter->FirstUnicastAddress;
    char text[INET_ADDRSTRLEN] = {};
    const auto* address =
        reinterpret_cast<const sockaddr_in*>(first->Address.lpSockaddr);
    if (::inet_ntop(AF_INET, &address->sin_addr, text, sizeof(text)) !=
        nullptr) {
      found[adapter->AdapterName] = {text, first->OnLinkPrefixLength};
    }
  }
  return found;
}

}  // namespace

std::vector<Network> Read() {
  std::vector<Network> networks;
  const auto addresses = Addresses();
  ComPtr<INetworkListManager> manager;
  ComPtr<IEnumNetworkConnections> connections;
  if (addresses.empty() ||
      FAILED(::CoCreateInstance(CLSID_NetworkListManager, nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&manager))) ||
      FAILED(manager->GetNetworkConnections(&connections))) {
    return networks;
  }
  ComPtr<INetworkConnection> connection;
  ULONG count = 0;
  while (connections->Next(1, connection.ReleaseAndGetAddressOf(), &count) ==
             S_OK &&
         count == 1) {
    GUID adapter = {}, id = {};
    ComPtr<INetwork> there;
    NLM_NETWORK_CATEGORY category = NLM_NETWORK_CATEGORY_PUBLIC;
    BSTR name = nullptr;
    if (FAILED(connection->GetAdapterId(&adapter))) {
      continue;
    }
    const auto address = addresses.find(Text(adapter));
    if (address == addresses.end() || FAILED(connection->GetNetwork(&there)) ||
        FAILED(there->GetNetworkId(&id)) ||
        FAILED(there->GetCategory(&category))) {
      continue;
    }
    Network network;
    if (SUCCEEDED(there->GetName(&name)) && name != nullptr) {
      network.name = Narrow(name);
      ::SysFreeString(name);
    }
    network.id = Text(id);
    network.is_private = category != NLM_NETWORK_CATEGORY_PUBLIC;
    network.address = address->second.first;
    network.prefix = address->second.second;
    networks.push_back(std::move(network));
  }
  return networks;
}

void Watch(HWND window, UINT message) {
  static HWND told = nullptr;
  static UINT say = 0;
  if (told != nullptr) {
    return;
  }
  told = window;
  say = message;
  HANDLE handle = nullptr;
  ::NotifyUnicastIpAddressChange(
      AF_INET,
      [](void*, MIB_UNICASTIPADDRESS_ROW*, MIB_NOTIFICATION_TYPE) {
        ::PostMessage(told, say, 0, 0);
      },
      nullptr, FALSE, &handle);
}

}  // namespace network
