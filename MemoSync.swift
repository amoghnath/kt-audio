import Foundation
import AppKit
import SQLite3
import CryptoKit

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let library = home.appendingPathComponent("Music/KT")
var source = home.appendingPathComponent("Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings")
let status = library.appendingPathComponent(".memo-sync-status")
let args = CommandLine.arguments
var all = args.contains("--all")
let probe = args.contains("--probe")

struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ text: String) { description = text }
}
func report(_ message: String) {
    let text = "\(Date())  \(message)\n"
    print(text, terminator: "")
    try? text.write(to: status, atomically: true, encoding: .utf8)
}
func readIndex() throws -> [[String:String]] {
    let contents = try fm.contentsOfDirectory(atPath: source.path)
    guard contents.contains("CloudRecordings.db") else { throw Failure("Voice Memos index not found") }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(source.appendingPathComponent("CloudRecordings.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        throw Failure("Cannot read Voice Memos index")
    }
    sqlite3_busy_timeout(db, 3000)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, "SELECT * FROM ZCLOUDRECORDING ORDER BY ZDATE", -1, &stmt, nil) == SQLITE_OK else {
        throw Failure("Voice Memos index has changed")
    }
    let keys = (0..<sqlite3_column_count(stmt)).map { String(cString: sqlite3_column_name(stmt,$0)) }
    guard keys.contains("ZPATH"), keys.contains(where: { $0 == "ZEVICTIONDATE" || $0.contains("TRASH") || $0.contains("DELET") }) else {
        throw Failure("Check deletion fields before importing. " + keys.joined(separator: " "))
    }
    var rows = [[String:String]]()
    while true {
        let result = sqlite3_step(stmt)
        if result == SQLITE_DONE { break }
        guard result == SQLITE_ROW else { throw Failure("Voice Memos index is busy") }
        var row = [String:String]()
        for (i,key) in keys.enumerated() where ["ZEVICTIONDATE","ZPATH","ZDATE","ZENCRYPTEDTITLE","ZCUSTOMLABEL","ZCUSTOMLABELFORSORTING","ZDURATION","ZTITLE"].contains(key) || key.contains("TRASH") || key.contains("DELET") {
            if let text = sqlite3_column_text(stmt,Int32(i)) { row[key] = String(cString: text) }
        }
        rows.append(row)
    }
    if probe { report("Index readable. \(rows.count) records. " + keys.joined(separator:" ")) }
    return rows
}

func digest(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let part = try file.read(upToCount: 1048576), !part.isEmpty { hash.update(data: part) }
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
}
func slug(_ title: String) -> String {
    let name = title.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    return name.isEmpty ? "Voice-Memo" : String(name.prefix(55))
}
func syncMemos() throws {
    let rows = try readIndex()
    if probe { return }
    var added = 0, pending = 0, matched = 0
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    var known = Set<String>()
    var bySize = [Int:[URL]]()
    for folder in try fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
        let audio = folder.pathExtension.lowercased() == "m4a" ? folder : folder.appendingPathComponent("audio.m4a")
        if let size = try? audio.resourceValues(forKeys:[.fileSizeKey]).fileSize {
            bySize[size,default:[]].append(audio)
            if let mark = try? String(contentsOf: folder.appendingPathComponent(".memo-id"), encoding:.utf8) { known.insert(mark) }
        }
    }
    for row in rows {
        if row["ZEVICTIONDATE"] != nil || row.contains(where: { ($0.key.contains("DELET") || $0.key.contains("TRASH")) && (Double($0.value) ?? 1) > 0 }) { continue }
        guard let path = row["ZPATH"], let date = row["ZDATE"].flatMap(Double.init), (Double(row["ZDURATION"] ?? "") ?? 0) > 0 else { continue }
        let title = ["ZENCRYPTEDTITLE","ZCUSTOMLABELFORSORTING","ZTITLE","ZCUSTOMLABEL"].compactMap{row[$0]}.first(where:{!$0.isEmpty}) ?? "Voice Memo"
        if !all && title.range(of:"(?i)\\bKT\\b",options:.regularExpression) == nil { continue }
        matched += 1
        let name = (path as NSString).lastPathComponent
        let file = source.appendingPathComponent(name)
        guard file.pathExtension.lowercased() == "m4a",
              let info = try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0, let modified = info.contentModificationDate, modified.timeIntervalSinceNow < -15 else { pending += 1; continue }
        let id = "\(name)|\(size)|\(modified.timeIntervalSince1970)"
        if known.contains(id) { continue }
        let hash = try digest(file)
        if let existing = bySize[size]?.first(where: { (try? digest($0)) == hash }) {
            let marker = existing.deletingLastPathComponent().appendingPathComponent(".memo-id")
            if existing.deletingLastPathComponent() != library && !fm.fileExists(atPath: marker.path) { try id.write(to: marker,atomically:true,encoding:.utf8) }
            continue
        }
        let timestamp = Date(timeIntervalSinceReferenceDate: date)
        let base = fmt.string(from:timestamp) + "_" + slug(title)
        var folder = library.appendingPathComponent(base)
        var i = 1
        while fm.fileExists(atPath:folder.path) { i += 1; folder = library.appendingPathComponent(base + "-\(i)") }
        let staging = library.appendingPathComponent(".partial-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("audio.m4a")
        try fm.copyItem(at:file,to:copy)
        guard try digest(copy) == hash, try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate == modified else { pending += 1; continue }
        try fm.setAttributes([.posixPermissions:0o600,.modificationDate:timestamp], ofItemAtPath:copy.path)
        try id.write(to: staging.appendingPathComponent(".memo-id"),atomically:true,encoding:.utf8)
        try fm.moveItem(at:staging,to:folder)
        bySize[size,default:[]].append(folder.appendingPathComponent("audio.m4a"))
        added += 1
    }
    report("Matched \(matched), copied \(added), unavailable or still recording \(pending).")
}
let background = args.contains("--background")
let config = home.appendingPathComponent(".local/share/kt/voice-memos.plist")
let job = home.appendingPathComponent("Library/LaunchAgents/local.kt.memos.plist")
let domain = "gui/\(getuid())"

func alert(_ title:String, _ message:String, _ buttons:[String]) -> Int {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = message
    for b in buttons { a.addButton(withTitle:b) }
    return a.runModal().rawValue - 1000
}

func launch(_ args:[String]) throws -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath:"/bin/launchctl")
    p.arguments = args
    try p.run()
    p.waitUntilExit()
    return p.terminationStatus
}
func save(_ dict:[String:Any], to url:URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList:dict,format:.binary,options:0)
    try data.write(to:url,options:.atomic)
}
func enable() throws {
    let data = try source.bookmarkData(options:[],includingResourceValuesForKeys:nil,relativeTo:nil)
    try save(["all":all,"folder":data],to:config)
    if fm.fileExists(atPath:job.path) {
        if try launch(["print",domain+"/local.kt.memos"]) == 0 { return }
    }
    try save(["Label":"local.kt.memos","ProgramArguments":["/usr/bin/open","-g","-j","-W",Bundle.main.bundlePath,"--args","--background"],"StartInterval":120,"RunAtLoad":true],to:job)
    guard try launch(["bootstrap",domain,job.path]) == 0 else { throw Failure("Copied once. Automatic copying could not start.") }
}
func setup() throws {
    let active = fm.fileExists(atPath:config.path)
    let choice = alert("Copy Voice Memos to Music/KT", "Choose which locally available recordings to copy now and every two minutes. Originals stay in Voice Memos. Deleting a memo there will keep its KT copy. The next window asks you to select the Voice Memos Recordings folder.", ["All Voice Memos","Only titles containing KT","Cancel"] + (active ? ["Stop automatic copies"] : []))
    if choice == 3 {
        _ = try launch(["bootout",domain+"/local.kt.memos"])
        if fm.fileExists(atPath:job.path) { try fm.removeItem(at:job) }
        try fm.removeItem(at:config)
        report("Automatic copies off.")
        return
    }
    guard choice == 0 || choice == 1 else { return }
    all = choice == 0
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = source
    panel.message = "Select the Voice Memos Recordings folder. If needed, press ⇧⌘G and enter " + source.path
    panel.prompt = "Allow access"
    guard panel.runModal() == .OK, let chosen = panel.url else { return }
    guard chosen.standardizedFileURL.path == source.standardizedFileURL.path else { throw Failure("Please select the Voice Memos Recordings folder.") }
    source = chosen
    try syncMemos()
    try enable()
    let result = try String(contentsOf:status,encoding:.utf8)
    _ = alert("Automatic copies enabled",result + "\nOpen KT Memo Sync again to change your selection or stop copying.",["OK"])
}
umask(0o077)
let interactive = !background && !probe && !args.contains("--test")
if interactive {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.activate(ignoringOtherApps:true)
}
do {
    try fm.createDirectory(at:library,withIntermediateDirectories:true)
    if interactive {
        try setup()
    } else {
        if background {
            let settings = try PropertyListSerialization.propertyList(from:Data(contentsOf:config),options:[],format:nil) as? [String:Any]
            guard let data = settings?["folder"] as? Data, let enabled = settings?["all"] as? Bool else { throw Failure("Missing folder permission") }
            all = enabled
            var stale = false
            let selected = try URL(resolvingBookmarkData:data,options:[.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale)
            guard selected.path == source.path else { throw Failure("Voice Memos folder moved") }
            source = selected
        }
        try syncMemos()
    }
} catch {
    report("Unable to sync. \(error)")
    if interactive { _ = alert("Could not enable automatic copies",String(describing:error) + "\nYou can still drag recordings from Voice Memos to Music/KT in Finder.",["OK"]) }
    exit(1)
}
