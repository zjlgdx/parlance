import Foundation
import ParlanceCore

#if canImport(Glibc)
  import Glibc
#endif

/// libcurl, FoundationNetworking's transport, sends even loopback requests through `http_proxy`,
/// while Darwin never proxies loopback hosts. A key may travel over plain HTTP only to a loopback
/// host (CLI design §7), so on Linux that host is added to `no_proxy` before the first request.
enum CLIProxyEnvironment {
  /// The `no_proxy` value that also exempts `url`'s loopback host, or nil when nothing needs to
  /// change. It follows libcurl: a non-empty lowercase `no_proxy` is the only one read, otherwise
  /// `NO_PROXY`; only the exact value `*` exempts every host. The host is `localhost` or a
  /// canonical `127.a.b.c`, as `BaseURLPolicy.isLoopback` accepts, so no CIDR support is needed.
  static func noProxy(adding url: URL, lowercase: String?, uppercase: String?) -> String? {
    guard BaseURLPolicy.isLoopback(url), let host = url.host(percentEncoded: false)?.lowercased()
    else { return nil }
    let current = (lowercase?.isEmpty == false ? lowercase : uppercase) ?? ""
    if current == "*" { return nil }
    let entries = current.split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespaces).lowercased()
    }
    if entries.contains(host) { return nil }
    return current.isEmpty ? host : current + "," + host
  }

  /// Call before the first request: libcurl reads the variable when a transfer starts. Tests
  /// pass `read` and `write` so they never touch the process environment.
  static func excludeLoopback(
    _ url: URL,
    read: (String) -> String? = { getenv($0).map { String(cString: $0) } },
    write: (String, String) -> Void = { setenv($0, $1, 1) }
  ) {
    if let value = noProxy(adding: url, lowercase: read("no_proxy"), uppercase: read("NO_PROXY")) {
      write("no_proxy", value)
    }
  }
}
