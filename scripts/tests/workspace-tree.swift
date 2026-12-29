import Foundation

@main struct WorkspaceChecks {
    @MainActor static func main() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let vault=LocalVault(directory:dir)
        let password=UUID().uuidString
        try vault.initialize(password:password,remember:false,initial:[:])
        let book=NoteBook(vault:vault)
        book.load()
        let h=Host(name:"Server",address:"example.invalid",user:"test",port:22,group:"A")
        let other=Host(name:"Other",address:"example.invalid",user:"test",port:2222,group:"B")
        var pg=PostgresProfile(name:"DB",group:"A",host:"example.invalid",user:"test",database:"sample")
        pg.sshHostID=h.id
        var n=MarkdownNote(title:"Alpha",group:"A",text:"body only\nserver")
        try book.put(n)
        try book.group("empty")
        var set=WorkspaceConnections(hosts:[h,other],profiles:[pg])
        for bad in [nil,h.id,UUID()] {
            do { try set.removeHost(h.id,replacement:bad); fatalError("Missing dependency guard") }
            catch { precondition(set.hosts.count == 2 && set.profiles[0].sshHostID == h.id) }
        }
        let index=WorkspaceIndex()
        func search(_ q:String) -> WorkspaceListing {
            index.listing([.ssh(h),.ssh(other),.postgres(pg),.note(n)],folders:book.groups,query:q)
        }
        let mixed:[WorkspaceItem] = [
            .note(MarkdownNote(title:"Result",group:"未分组")),
            .note(MarkdownNote(title:"Result",group:"Group 10")),
            .note(MarkdownNote(title:"Other",group:"Group 2",text:"Result"))
        ]
        for q in ["","Result"] {
            let ordered=index.listing(mixed,folders:["未分组"],query:q)
            precondition(ordered.groups == ["Group 2","Group 10","未分组"])
        }
        let categorized=index.listing([.ssh(h),.ssh(other),.postgres(pg),.note(n)],folders:book.groups,query:"",categorized:true)
        precondition(categorized.groups == ["SSH","数据库","便签"])
        precondition(categorized.owners[h.id] == "SSH" && categorized.owners[n.id] == "便签")
        precondition(categorized.rows["SSH"]?.count == 2 && categorized.rows["empty"] == nil)
        let categorySearch=index.listing([.ssh(h),.ssh(other),.postgres(pg),.note(n)],folders:book.groups,query:"server",categorized:true)
        precondition(categorySearch.groups == ["SSH","便签"] && categorySearch.snippets[n.id] == "server")
        precondition(h.group == "A" && n.group == "A")
        let all=search("")
        precondition(all.rows["A"] == [n.id,pg.id,h.id])
        precondition(all.step(.group("A"),by:1,collapsed:["A"],itemsOnly:false) == .group("B"))
        precondition(all.step(.group("A"),by:1,collapsed:[],itemsOnly:false) == .item(n.id))
        precondition(all.step(.item(pg.id),by:-1,collapsed:[],itemsOnly:true) == .item(n.id))
        precondition(search("empty").groups == ["empty"])
        precondition(search("2222").owners[other.id] == "B")
        let found=search("server")
        precondition(found.rows["A"] == [n.id,h.id] && found.snippets[n.id] == "server")
        var newerHost=h
        var newerProfile=pg
        func byDate() -> [UUID] {
            index.listing([.postgres(newerProfile),.note(n),.ssh(newerHost)],folders:[],query:"").rows["A"]!
        }
        newerProfile.modified=n.modified.addingTimeInterval(10)
        newerHost.modified=n.modified.addingTimeInterval(20)
        precondition(byDate() == [h.id,pg.id,n.id])
        newerProfile.modified=newerHost.modified
        precondition(byDate() == [pg.id,h.id,n.id])
        newerHost.modified=nil
        precondition(byDate() == [pg.id,n.id,h.id])
        let hostRoundtrip=try JSONDecoder().decode(Host.self,from:JSONEncoder().encode(newerHost))
        precondition(hostRoundtrip.modified == nil)
        newerHost.modified=n.modified.addingTimeInterval(30)
        let updated=try JSONDecoder().decode(Host.self,from:JSONEncoder().encode(newerHost))
        let updatedProfiles=try PostgresProfile.decode(JSONEncoder().encode([newerProfile]))
        precondition(updated.modified == newerHost.modified && updatedProfiles.first?.modified == newerProfile.modified)
        n.text="edited"; n.touch()
        precondition(search("server").rows["A"] == [h.id])
        precondition(search("missing").groups.isEmpty)
        precondition(WorkspaceIndex.folderKey("A") != WorkspaceIndex.folderKey("B"))
        book.edit(n.id,text:"unsaved draft")
        set.moveGroup("A",to:"Renamed")
        try book.reorganize("A",to:"Renamed",hosts:set.hosts,profiles:set.profiles)
        precondition(book.item(n.id)?.text == "unsaved draft" && book.groups.contains("Renamed"))
        try set.removeHost(h.id,replacement:other.id)
        precondition(set.hosts.count == 1 && set.profiles[0].sshHostID == other.id)
        set.moveGroup("Renamed",to:"B")
        try book.reorganize("Renamed",to:"B",hosts:set.hosts,profiles:set.profiles)
        let reopened=LocalVault(directory:dir)
        try reopened.unlock(password:password,remember:false)
        let saved=NoteBook(vault:reopened)
        saved.load()
        let savedHosts=try JSONDecoder().decode([Host].self,from:reopened.read("hosts.v1")!)
        let savedProfiles=try PostgresProfile.decode(reopened.read(PostgresProfile.vaultAccount)!)
        precondition(savedHosts.map(\.id) == [other.id] && savedProfiles == set.profiles)
        precondition(saved.item(n.id)?.group == "B" && saved.groups.contains("empty") && !saved.groups.contains("Renamed"))
        let sample=(0..<1000).map { i in
            WorkspaceItem.note(MarkdownNote(title:"Note \(i)",group:"G\(i%40)",text:String(repeating:"abc ",count:500)+"match"))
        }
        let clock=ContinuousClock()
        let elapsed=clock.measure { precondition(index.listing(sample,folders:[],query:"match").owners.count == 1000) }
        print("PASS: natural group order, ungrouped last, mixed navigation, modification dates, legacy and timestamp roundtrip, cache invalidation, empty groups, SSH dependencies, atomic rename and move, draft preservation")
        print("1000 notes across 40 groups, uncached search:",elapsed)
    }
}
