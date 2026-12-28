import java.io.FileInputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.*;
import java.util.*;

/**
 * Signs what tool/release.ps1 says about a new version, with the key that also
 * signs the Android app: java tool/SignUpdate.java KEY.PROPERTIES VALUES OUT
 */
public class SignUpdate {
  public static void main(String[] args) throws Exception {
    Path properties = Path.of(args[0]);
    Properties key = new Properties();
    try (FileInputStream in = new FileInputStream(properties.toFile())) {
      key.load(in);
    }
    Path store = properties.toAbsolutePath().getParent().resolve(key.getProperty("storeFile"));
    KeyStore keys = KeyStore.getInstance(store.toFile(), key.getProperty("storePassword").toCharArray());
    PrivateKey secret =
        (PrivateKey) keys.getKey(key.getProperty("keyAlias"), key.getProperty("keyPassword").toCharArray());
    String values = Files.readString(Path.of(args[1])).strip();
    Signature signature = Signature.getInstance("SHA256withRSA");
    signature.initSign(secret);
    signature.update(("tailleaf update\n" + values).getBytes(StandardCharsets.UTF_8));
    String signed = Base64.getEncoder().encodeToString(signature.sign());
    // The app must never see half of it.
    Path half = Path.of(args[2] + ".new");
    Files.writeString(half, values + "\n" + signed + "\n");
    Files.move(half, Path.of(args[2]), StandardCopyOption.REPLACE_EXISTING);
  }
}
