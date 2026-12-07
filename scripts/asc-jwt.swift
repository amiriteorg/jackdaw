import CryptoKit
import Foundation
// Prints a 15-minute App Store Connect API token to stdout. Reads ASC_KEY_ID, ASC_ISSUER_ID.
let env = ProcessInfo.processInfo.environment
let keyID = env["ASC_KEY_ID"]!, issuer = env["ASC_ISSUER_ID"]!
let path = NSString(string: "~/.appstoreconnect/private_keys/AuthKey_\(keyID).p8").expandingTildeInPath
let key = try P256.Signing.PrivateKey(pemRepresentation: try String(contentsOfFile: path, encoding: .utf8))
func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
let now = Int(Date().timeIntervalSince1970)
let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"])
let claims = try JSONSerialization.data(withJSONObject: ["iss": issuer, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"])
let input = b64(header) + "." + b64(claims)
let sig = try key.signature(for: Data(input.utf8)).rawRepresentation
print(input + "." + b64(sig))
