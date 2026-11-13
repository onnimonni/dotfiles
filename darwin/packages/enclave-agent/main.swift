// enclave-agent: ssh-agent backed by Secure Enclave keys. Every signature
// says which app and command asked for it, in the Touch ID prompt and the log.
// https://github.com/onnimonni/dotfiles
import CryptoKit
import Darwin
import Foundation
import LocalAuthentication

let homepage = "https://github.com/onnimonni/dotfiles"
let keyType = "ecdsa-sha2-nistp256"
let keyDir = ProcessInfo.processInfo.environment["ENCLAVE_AGENT_DIR"]
  ?? NSHomeDirectory() + "/.ssh/enclave"

func log(_ message: String) {
  let stamp = ISO8601DateFormatter().string(from: Date())
  FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
}

func die(_ message: String) -> Never {
  FileHandle.standardError.write(Data("enclave-agent: \(message)\n".utf8))
  exit(1)
}

// MARK: - SSH wire format

struct WireError: Error {}

struct Reader {
  let data: [UInt8]
  var pos = 0
  init(_ data: [UInt8]) { self.data = data }

  mutating func bytes(_ n: Int) throws -> [UInt8] {
    guard n >= 0, pos + n <= data.count else { throw WireError() }
    defer { pos += n }
    return Array(data[pos..<pos + n])
  }
  mutating func u8() throws -> UInt8 { try bytes(1)[0] }
  mutating func u32() throws -> UInt32 {
    try bytes(4).reduce(0) { $0 << 8 | UInt32($1) }
  }
  mutating func string() throws -> [UInt8] { try bytes(Int(u32())) }
  mutating func text() throws -> String { String(decoding: try string(), as: UTF8.self) }
}

extension Array where Element == UInt8 {
  mutating func putU32(_ v: UInt32) {
    append(contentsOf: [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)])
  }
  mutating func putString(_ s: [UInt8]) {
    putU32(UInt32(s.count))
    append(contentsOf: s)
  }
  mutating func putString(_ s: String) { putString(Array(s.utf8)) }
  mutating func putMPInt(_ v: [UInt8]) {
    var b = Array(v.drop { $0 == 0 })
    if let first = b.first, first & 0x80 != 0 { b.insert(0, at: 0) }
    putString(b)
  }
}

// MARK: - Keys

struct KeyMeta: Codable { var touchID: Bool }

struct EnclaveKey {
  let name: String
  let blob: Data
  let touchID: Bool
  let publicKey: P256.Signing.PublicKey

  var wireBlob: [UInt8] {
    var b = [UInt8]()
    b.putString(keyType)
    b.putString("nistp256")
    b.putString(Array(publicKey.x963Representation))
    return b
  }

  var comment: String { "\(name)@\(ProcessInfo.processInfo.hostName)" }
  var authorizedKey: String { "\(keyType) \(Data(wireBlob).base64EncodedString()) \(comment)" }

  static func load(_ name: String) -> EnclaveKey? {
    guard let blob = FileManager.default.contents(atPath: "\(keyDir)/\(name).key"),
      let metaData = FileManager.default.contents(atPath: "\(keyDir)/\(name).json"),
      let meta = try? JSONDecoder().decode(KeyMeta.self, from: metaData),
      // Rebuilding the key handle doesn't need user presence, only signing does
      let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
    else { return nil }
    return EnclaveKey(name: name, blob: blob, touchID: meta.touchID, publicKey: key.publicKey)
  }

  static func all() -> [EnclaveKey] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: keyDir)) ?? []
    return files.filter { $0.hasSuffix(".key") }.sorted()
      .compactMap { load(String($0.dropLast(4))) }
  }

  static func generate(_ name: String, touchID: Bool) throws -> EnclaveKey {
    var flags: SecAccessControlCreateFlags = [.privateKeyUsage]
    // userPresence = Touch ID, or the login password on Macs without a sensor
    if touchID { flags.insert(.userPresence) }
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, flags, nil)
    else { die("could not create access control") }
    let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)

    try FileManager.default.createDirectory(
      atPath: keyDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // The blob is wrapped by this Mac's Secure Enclave and useless anywhere else
    FileManager.default.createFile(
      atPath: "\(keyDir)/\(name).key", contents: key.dataRepresentation,
      attributes: [.posixPermissions: 0o600])
    FileManager.default.createFile(
      atPath: "\(keyDir)/\(name).json", contents: try JSONEncoder().encode(KeyMeta(touchID: touchID)))
    let enclaveKey = EnclaveKey(name: name, blob: key.dataRepresentation, touchID: touchID, publicKey: key.publicKey)
    FileManager.default.createFile(
      atPath: "\(keyDir)/\(name).pub", contents: Data((enclaveKey.authorizedKey + "\n").utf8))
    return enclaveKey
  }

  func sign(_ data: [UInt8], reason: String) throws -> [UInt8] {
    let context = LAContext()
    if touchID {
      context.localizedCancelTitle = "Deny"
      let done = DispatchSemaphore(value: 0)
      var authError: Error?
      context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
        if !ok { authError = error ?? WireError() }
        done.signal()
      }
      done.wait()
      if let authError { throw authError }
    }
    // Reuse the evaluated context so the enclave doesn't prompt a second time
    let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
    let raw = Array(try key.signature(for: Data(data)).rawRepresentation)
    var rs = [UInt8]()
    rs.putMPInt(Array(raw[0..<32]))
    rs.putMPInt(Array(raw[32..<64]))
    var signature = [UInt8]()
    signature.putString(keyType)
    signature.putString(rs)
    return signature
  }
}

// MARK: - Who is asking

struct Proc {
  let pid: pid_t
  let ppid: pid_t
  let path: String
  let argv: [String]
  var name: String { (argv.first.map { ($0 as NSString).lastPathComponent }) ?? (path as NSString).lastPathComponent }
  var command: String { argv.isEmpty ? name : ([name] + argv.dropFirst()).joined(separator: " ") }

  init?(_ pid: pid_t) {
    // Unlike proc_pidinfo, KERN_PROC_PID also works for root-owned parents like login
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    var pathBuf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
    self.pid = pid
    self.ppid = info.kp_eproc.e_ppid
    self.path = String(cString: pathBuf)
    self.argv = Proc.arguments(pid)
  }

  static func arguments(_ pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
    let argc = buf.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    var i = 4
    while i < size && buf[i] != 0 { i += 1 }  // exec path
    while i < size && buf[i] == 0 { i += 1 }
    var args = [String]()
    while args.count < argc && i < size {
      let start = i
      while i < size && buf[i] != 0 { i += 1 }
      args.append(String(decoding: buf[start..<i], as: UTF8.self))
      i += 1
    }
    return args
  }

  /// Outermost .app bundle in the executable path, e.g. "Visual Studio Code"
  var appName: String? {
    guard let range = path.range(of: ".app/") else { return nil }
    return (String(path[..<range.lowerBound]) as NSString).lastPathComponent
  }
}

func peerPID(_ fd: Int32) -> pid_t {
  var pid: pid_t = 0
  var len = socklen_t(MemoryLayout<pid_t>.size)
  // SOL_LOCAL = 0, LOCAL_PEERPID = 0x002 (sys/un.h)
  return getsockopt(fd, 0, 0x002, &pid, &len) == 0 ? pid : 0
}

func processChain(_ pid: pid_t) -> [Proc] {
  var chain = [Proc]()
  var pid = pid
  while pid > 1, chain.count < 32, let proc = Proc(pid) {
    chain.append(proc)
    pid = proc.ppid
  }
  return chain
}

let shells: Set<String> = ["zsh", "-zsh", "bash", "-bash", "fish", "-fish", "sh", "dash", "nu", "login", "tmux", "screen", "sshd"]

struct Caller {
  let chain: [Proc]

  var app: String { chain.lazy.compactMap(\.appName).first ?? chain.last?.name ?? "unknown process" }

  /// Index of what the user typed: the outermost process below their shell or app
  var topIndex: Int {
    var top = 0
    for (i, proc) in chain.enumerated() {
      if shells.contains(proc.name) || proc.appName != nil { break }
      top = i
    }
    return top
  }

  /// Programs between the command and the app, e.g. an AI agent that ran it
  var via: [String] {
    var names = [String]()
    for proc in chain.dropFirst(topIndex + 1) {
      if proc.appName != nil { break }
      if !shells.contains(proc.name), !names.contains(proc.name) { names.append(proc.name) }
    }
    return names
  }

  var command: String {
    let text = chain.isEmpty ? "unknown" : chain[topIndex].command
    return text.count > 100 ? String(text.prefix(99)) + "…" : text
  }

  /// Destination and remote command from the ssh client's arguments
  var sshTarget: (host: String, remote: [String])? {
    guard let ssh = chain.first, ssh.name == "ssh" else { return nil }
    let withValue = Set("BbcDEeFIiJLlmOoPpQRSWw")
    var args = ssh.argv.dropFirst()[...]
    while let arg = args.first, arg.hasPrefix("-"), arg.count > 1 {
      args = args.dropFirst()
      if arg.count == 2, withValue.contains(arg.last!) { args = args.dropFirst() }
    }
    guard let host = args.first else { return nil }
    return (host, Array(args.dropFirst()))
  }
}

/// Human readable description of what this signature will be used for
func describe(_ data: [UInt8], _ caller: Caller) -> String {
  var r = Reader(data)
  if data.starts(with: Array("SSHSIG".utf8)) {
    _ = try? r.bytes(6)
    let namespace = (try? r.text()) ?? "?"
    return namespace == "git" ? "sign a git commit or tag" : "sign data for \(namespace)"
  }
  // userauth request: session id, type 50, user, service, "publickey", ...
  _ = try? r.string()
  _ = try? r.u8()
  let user = (try? r.text()) ?? "?"
  guard let target = caller.sshTarget else { return "log in as \(user)" }
  let host = target.host.split(separator: "@").last.map(String.init) ?? target.host
  let remote = target.remote.joined(separator: " ")
  let repo = remote.split(separator: " ").dropFirst().joined(separator: " ")
    .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
  if remote.hasPrefix("git-receive-pack") { return "push to \(host):\(repo)" }
  if remote.hasPrefix("git-upload-pack") { return "fetch from \(host):\(repo)" }
  return remote.isEmpty ? "log in to \(user)@\(host)" : "run “\(remote)” on \(user)@\(host)"
}

// MARK: - Agent protocol

enum Msg {
  static let failure: UInt8 = 5
  static let requestIdentities: UInt8 = 11
  static let identitiesAnswer: UInt8 = 12
  static let signRequest: UInt8 = 13
  static let signResponse: UInt8 = 14
}

func respond(_ message: [UInt8], _ caller: Caller) -> [UInt8] {
  var r = Reader(message)
  guard let type = try? r.u8() else { return [Msg.failure] }
  switch type {
  case Msg.requestIdentities:
    let keys = EnclaveKey.all()
    var out: [UInt8] = [Msg.identitiesAnswer]
    out.putU32(UInt32(keys.count))
    for key in keys {
      out.putString(key.wireBlob)
      out.putString(key.comment)
    }
    return out
  case Msg.signRequest:
    guard let blob = try? r.string(), let data = try? r.string(),
      let key = EnclaveKey.all().first(where: { $0.wireBlob == blob })
    else { return [Msg.failure] }
    let operation = describe(data, caller)
    let via = caller.via.isEmpty ? "" : " via \(caller.via.joined(separator: " → "))"
    let summary = "\(operation) for “\(caller.command)”\(via) in \(caller.app)"
    let chain = caller.chain.map { "\($0.name)[\($0.pid)]" }.joined(separator: " ← ")
    do {
      // Touch ID dialog reads: "enclave-agent is trying to <reason>"
      let signature = try key.sign(data, reason: summary)
      log("signed with \(key.name): \(summary) (\(chain))")
      var out: [UInt8] = [Msg.signResponse]
      out.putString(signature)
      return out
    } catch {
      log("denied \(key.name): \(summary) (\(chain)): \(error.localizedDescription)")
      return [Msg.failure]
    }
  default:
    // Includes extensions like session-bind@openssh.com; ssh carries on without them
    return [Msg.failure]
  }
}

func readFull(_ fd: Int32, _ count: Int) -> [UInt8]? {
  var buf = [UInt8](repeating: 0, count: count)
  var got = 0
  while got < count {
    let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, count - got) }
    if n <= 0 { return nil }
    got += n
  }
  return buf
}

func writeFull(_ fd: Int32, _ bytes: [UInt8]) {
  var sent = 0
  while sent < bytes.count {
    let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + sent, bytes.count - sent) }
    if n <= 0 { return }
    sent += n
  }
}

func handle(_ fd: Int32) {
  defer { close(fd) }
  // Resolve the caller once, while the ssh client is certainly still alive
  let caller = Caller(chain: processChain(peerPID(fd)))
  while let header = readFull(fd, 4) {
    let length = Int(header.reduce(0) { $0 << 8 | UInt32($1) })
    guard length > 0, length <= 256 * 1024, let message = readFull(fd, length) else { return }
    let reply = respond(message, caller)
    var framed = [UInt8]()
    framed.putString(reply)
    writeFull(fd, framed)
  }
}

func serve(_ path: String) -> Never {
  signal(SIGPIPE, SIG_IGN)
  try? FileManager.default.createDirectory(
    atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
    attributes: [.posixPermissions: 0o700])
  unlink(path)
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { die("socket: \(String(cString: strerror(errno)))") }
  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  let pathBytes = Array(path.utf8)
  guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { die("socket path too long") }
  withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: pathBytes) }
  let bound = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard bound == 0 else { die("bind \(path): \(String(cString: strerror(errno)))") }
  chmod(path, 0o600)
  guard listen(fd, 16) == 0 else { die("listen: \(String(cString: strerror(errno)))") }
  log("listening on \(path) with keys from \(keyDir)")
  while true {
    let client = accept(fd, nil, nil)
    if client < 0 { continue }
    Thread.detachNewThread { handle(client) }
  }
}

// MARK: - CLI

let usage = """
  enclave-agent - ssh-agent with Secure Enclave keys that shows who is asking
  \(homepage)

  Usage:
    enclave-agent agent <socket>              Serve keys from \(keyDir)
    enclave-agent keygen <name> [--touch-id]  Create a key (Touch ID per use with --touch-id)
    enclave-agent list                        Print public keys
  """

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "agent" where args.count == 2:
  serve(args[1])
case "keygen" where args.count >= 2:
  guard args[1].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
    die("key name may only contain letters, digits, - and _")
  }
  if EnclaveKey.load(args[1]) != nil { die("key \(args[1]) already exists in \(keyDir)") }
  do {
    print(try EnclaveKey.generate(args[1], touchID: args.contains("--touch-id")).authorizedKey)
  } catch {
    die("keygen failed: \(error)")
  }
case "list":
  EnclaveKey.all().forEach { print($0.authorizedKey) }
default:
  print(usage)
  exit(args.isEmpty || args.first == "--help" || args.first == "-h" ? 0 : 2)
}
