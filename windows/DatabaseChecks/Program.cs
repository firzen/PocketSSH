using PocketSSH;

void Check(string expected,string actual)
{
    if(expected!=actual)throw new Exception($"Expected {expected}, got {actual}");
}

foreach(var statement in new[]{
    "select 'a;''b';",
    "select \"a;b\";",
    "select $body$a; b$body$;",
    "select /* ; /* ; */ */ 2;",
    "select -- ;\n 2;"
}){
    var query=statement+"select 3;";
    Check(statement,DatabaseSql.Current(query,2,false));
    Check("select 3;",DatabaseSql.Current(query,query.Length,false));
}
Check("select 3;",DatabaseSql.Current("select 2 # ;\n;select 3;",16,true));
Check("",DatabaseSql.Current("select 'oops; delete from example;",0,false));
Check("",DatabaseSql.Current("select /* unterminated",0,false));
Check("\"hello,world\",\"a\"\"b\",\"a\nb\",,\"\"",DatabaseSql.CsvRow(["hello,world","a\"b","a\nb",null,""]));
Check("SELECT",DatabaseSql.Token.Match("SELECT 1").Value);
Console.WriteLine("Passed SQL scope, highlighting and CSV checks.");

var first = new System.Text.Json.Nodes.JsonObject
{
    ["id"] = "primary", ["name"] = "Primary", ["sshHostID"] = "A",
    ["password"] = null, ["modified"] = 1
};
var copy = DatabaseProfiles.Copy(first, "secondary", "Secondary");
if (copy.ContainsKey("password") || copy.ContainsKey("modified") || !first.ContainsKey("password"))
    throw new Exception("Copy must strip credentials and timestamp without changing source");
Check("secondary", copy["id"]!.ToString());
Check("Secondary", copy["name"]!.ToString());
var unrelated = new System.Text.Json.Nodes.JsonObject { ["sshHostID"] = "other" };
var rebound = DatabaseProfiles.Rebind([first, copy, unrelated], "a", "new", 17);
Check("new", rebound[0]["sshHostID"]!.ToString());
Check("new", rebound[1]["sshHostID"]!.ToString());
Check("17", rebound[1]["modified"]!.ToString());
Check("A", first["sshHostID"]!.ToString());
Check("A", copy["sshHostID"]!.ToString());
if (!ReferenceEquals(rebound[2], unrelated)) throw new Exception("Unrelated tunnel changed");
Console.WriteLine("Passed database profile copy and tunnel reassignment checks.");
