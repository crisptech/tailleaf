#ifndef RUNNER_NETWORK_H_
#define RUNNER_NETWORK_H_

#include <windows.h>

#include <string>
#include <vector>

// The networks that this computer is in, apart from Tailscale and virtual ones.
namespace network {

struct Network {
  // What Windows calls it, the same each time.
  std::string id;
  std::string name;
  // Whether it is a private one, where other devices may reach this computer.
  bool is_private = false;
  // The address of this computer in there, and how many bits of it all share.
  std::string address;
  int prefix = 0;
};

// Takes a moment. COM has to be there on this thread.
std::vector<Network> Read();

// Posts |message| to |window| whenever an address comes or goes, until the app ends.
void Watch(HWND window, UINT message);

}  // namespace network

#endif  // RUNNER_NETWORK_H_
