"""Offline contract checks. No Flutter, Cargo, SDK or network required."""
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import tomllib
import xml.etree.ElementTree as ET

BASE = Path(__file__).resolve().parent.parent
def read(path):
    return (BASE / path).read_text(encoding="utf-8")

def check_platform():
    ns = "{http://schemas.android.com/apk/res/android}"
    tree = ET.fromstring(read("android/AndroidManifest.xml"))
    assert tree.find("application").get(ns + "allowBackup") == "false"
    permissions = {v.get(ns+"name") for v in tree.findall("uses-permission")}
    assert "android.permission.MANAGE_EXTERNAL_STORAGE" not in permissions
    java = "\n".join(f.read_text() for f in (BASE / "android").glob("*.kt"))
    for item in ["activity", "receiver", "service"]:
        for node in tree.findall("application/" + item):
            name = node.get(ns+"name").lstrip(".")
            assert re.search(r"\bclass " + name + r"\b", java), name
    rust = read("core/src/api.rs")
    for name in re.findall(r"external fun (\w+)", java):
        assert "Java_org_filetrans_filetrans_Transfer_" + name in rust
    dart = "\n".join(f.read_text() for f in (BASE / "app/lib").glob("*.dart"))
    channel = re.search(r"MethodChannel\('([^']+)'", dart).group(1)
    assert '"' + channel + '"' in java
    native = set(re.findall(r"""platform\s*\.invoke(?:List|Map)?Method(?:<[^>]+>)?\(\s*'([^']+)'""", dart))
    native.update(["files","folder"])
    for name in native:
        assert '"' + name + '"' in java, name
    commands = set(re.findall(r"request\(\s*'([a-z]+)'", dart)) | {"accept","cancel"}
    for name in commands:
        assert '"' + name + '"' in rust, name
    statuses = set(re.findall(r'job.update\("([a-z]+)"', read("core/src/network.rs")))
    statuses.update(re.findall(r'\.status = "([a-z]+)"',read("core/src/state.rs")))
    statuses.update(["queued","code"])
    assert all("'" + status + "':" in dart for status in statuses)
    print(f"Platform wiring: {len(commands)} commands, {len(native)} Android handlers, {len(statuses)} states")

def check_android_storage():
    kotlin = read("android/Storage.kt")
    rust = read("core/src/documents.rs")
    operations = set(re.findall(r'"op"\s*:\s*"([a-z]+)"', rust))
    handlers = set(re.findall(r'"([a-z]+)"\s*->', kotlin))
    assert operations == handlers == {"read", "list", "begin", "entry", "publish", "discard"}
    assert 'fun storage(request: ByteArray): ByteArray' in read("android/Transfer.kt")
    assert '"storage", "([B)[B"' in read("core/src/storage_jni.c")
    assert 'if (write) "rw" else "r"' in kotlin
    assert 'put(Media.IS_PENDING, 1)' in kotlin and 'put(Media.IS_PENDING, 0)' in kotlin
    schema = re.search(r'"""(CREATE TABLE IF NOT EXISTS nodes.*?)"""',kotlin,re.S).group(1)
    db = sqlite3.connect(":memory:")
    db.execute(schema)
    queries = re.findall(r'"((?:INSERT|SELECT) [^"]+)"',kotlin)
    for query in queries:
        db.execute("EXPLAIN " + query, (None,) * query.count("?"))
    insert = next(q for q in queries if q.startswith("INSERT INTO nodes"))
    lookup = next(q for q in queries if q.startswith("SELECT uri"))
    for stage in ("one","two"):
        db.execute(insert,(stage,"","content://local/"+stage,"partial",1,"tree","output"))
        db.execute(insert,(stage,"照片.jpg","content://local/"+stage+"/photo","照片.jpg",0,None,None))
    assert db.execute(lookup,("two","照片.jpg")).fetchone()[0] == "content://local/two/photo"
    db.execute("DELETE FROM nodes WHERE stage=?",("one",))
    assert db.execute(lookup,("one","")).fetchone() is None
    assert db.execute(lookup,("two","")).fetchone()[0] == "content://local/two"
    print(f"Android storage: {len(operations)} operations, scoped document lookup and cleanup passed")

def check_storage():
    code = read("core/src/state.rs")
    schema = re.search(r'execute_batch\("([^"]+)"',code).group(1)
    sql = re.findall(r'"((?:INSERT|UPDATE|SELECT|DELETE) [^"]+)"',code)
    db = sqlite3.connect(":memory:")
    db.executescript(schema)
    def execute(query, params):
        return db.execute(query, {str(i): value for i, value in enumerate(params, 1)})
    def statement(prefix):
        return next(q for q in sql if q.startswith(prefix))
    for query in sql:
        params = max([int(n) for n in re.findall(r"\?(\d+)", query)] or [0])
        execute("EXPLAIN " + query, [None] * params)
    for key in ("first","second"):
        execute(statement("INSERT OR IGNORE INTO partials"),("hash","/tmp",key))
    assert execute(statement("SELECT stage"),("hash","/tmp")).fetchone() == ("first",)
    for key in ("first","second"):
        execute(statement("INSERT OR REPLACE INTO tasks"),(key,json.dumps({"stage":key})))
    assert execute(statement("DELETE FROM partials WHERE stage=?1 AND"),("first","/tmp","wrong")).rowcount == 0
    execute(statement("UPDATE tasks"),("first",))
    stages = [json.loads(v[0])["stage"] for v in db.execute(statement("SELECT body"))]
    assert stages == ["second",""]
    print(f"SQLite: {len(sql)} queries compiled, partial lookup and scoped cleanup passed")

if __name__ == "__main__":
    manifest = tomllib.loads(read("core/Cargo.toml"))
    version = manifest["dependencies"]["flutter_rust_bridge"]["version"].lstrip("=")
    assert "flutter_rust_bridge: " + version in read("app/pubspec.yaml")
    assert "--version " + version in read(".github/workflows/build.yml")
    assert manifest["package"]["name"] in read("scripts/build.sh")
    subprocess.run(["bash","-n",str(BASE/"scripts/build.sh")],check=True)
    ET.fromstring(read("scripts/filetrans.svg"))
    check_platform()
    check_storage()
    check_android_storage()
