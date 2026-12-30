"""Offline structural checks. Run with Python 3 and Node.js."""
import json
import re
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

root = Path(__file__).resolve().parents[1]
params = {}
for path in root.glob('configs/userparameter*.conf'):
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        if line.startswith("UserParameter="):
            name, cmd = line[14:].split(",", 1)
            params[name.removesuffix("[*]")] = cmd

def walk(data):
    if isinstance(data, dict):
        yield data
        for child in data.values():
            yield from walk(child)
    elif isinstance(data, list):
        for child in data:
            yield from walk(child)

def check_key(key):
    name, _, args = key.partition("[")
    if not name.startswith("1c."):
        return
    assert name in params, key
    script = re.search(r"/scripts/([\w.]+[.]sh)", params[name])
    if script:
        assert (root / "scripts" / script[1]).exists(), name
    arity = len(args[:-1].split(",")) if args else 0
    assert arity == max([0] + list(map(int, re.findall(r"\$(\d)", params[name])))), key

def check_lock(key, pattern):
    event = key.split(".")[-1]
    expected = {"lock":"2", "timeout":"3", "deadlock":"1", "wait":"12.345"}[event]
    summary = "deadlock: 1\ntimeout: 3\nlock: 2\nwait: 12.345\n"
    assert re.search(pattern, summary).group(1) == expected
    assert not re.search(pattern, "context=" + event + ": 100")

for path in sorted(root.glob("1c*.xml")):
    xml = ET.parse(path)
    assert xml.findtext("version") == "4.4"
    items = xml.findall(".//items/item") + xml.findall(".//item_prototypes/item_prototype") + xml.findall(".//discovery_rules/discovery_rule")
    for item in items:
        if item.findtext("key", "").startswith("1c.ws.locks."):
            check_lock(item.findtext("key"),item.findtext("preprocessing/step/params").splitlines()[0])
        if item.findtext("type", "ZABBIX_PASSIVE") in ("ZABBIX_PASSIVE", "ZABBIX_ACTIVE", "0", "7"):
            check_key(item.findtext("key", ""))
    print(path.name, len(items))

variants = set()
for path in sorted(root.glob("1c*.json")):
    data = json.loads(path.read_text(encoding="utf-8-sig"))["zabbix_export"]
    assert data["version"] == "8.0"
    ids = [x["uuid"] for x in walk(data) if "uuid" in x]
    assert len(set(ids)) == len(ids)
    assert all(re.fullmatch("[0-9a-f]{32}", u) for u in ids)
    count = 0
    for template in data["templates"]:
        macros = {x["macro"] for x in template.get("macros", [])}
        assert set(re.findall(r"\{\$[\w.]+\}", json.dumps(template))) <= macros
        items = template.get("items", []) + template.get("discovery_rules", [])
        keys = {item["key"] for item in items}
        assert len(keys) == len(items)
        for rule in template.get("discovery_rules", []):
            items.extend(rule.get("item_prototypes", []))
        count += len(items)
        for item in items:
            if item["key"].startswith("1c.ws.locks."):
                check_lock(item["key"],item["preprocessing"][0]["parameters"][0])
            if item.get("type", "ZABBIX_PASSIVE") in ("ZABBIX_PASSIVE", "ZABBIX_ACTIVE"):
                check_key(item["key"])
            if "master_item" in item:
                assert item["master_item"]["key"] in keys, item["key"]
        for obj in walk(template):
            if obj.get("type") in ("JAVASCRIPT", "SCRIPT"):
                code = obj["params"] if obj["type"] == "SCRIPT" else obj["parameters"][0]
                harness = """
                const assert = require('assert');
                const run = new Function('value',require('fs').readFileSync(0,'utf8'));
                if (process.argv[1] === 'wmi') {
                    const row = (Name,ProcessId,WorkingSetSize,CommandLine) =>
                        ({Name,ProcessId,WorkingSetSize,CommandLine});
                    const rows = [row('RPHOST.EXE',21,100),row('rphost.exe',3,'20'),
                                  row('ragent.exe',4,10,'ragent.exe -debug')];
                    const result = JSON.parse(run(JSON.stringify(rows)));
                    assert.deepStrictEqual(result.rphost,{count:2,memory:120,signature:'[3,21]'});
                    assert.strictEqual(result.ragent.debug,1);
                    assert.strictEqual(result.rmngr.count,0);
                    assert.throws(()=>run('[{}]'));
                    assert.throws(()=>run('null'));
                } else {
                    const discover = ports => JSON.parse(run(JSON.stringify({ports})));
                    const ports = discover('1545,1546,1545');
                    assert.deepStrictEqual((ports.data||ports).map(x=>String(x['{#RAS_PORT}'])),['1545','1546']);
                    for (const value of ['0','65536','1545,,1546','abc']) assert.throws(()=>discover(value));
                }
                """
                variant = "wmi" if "windows" in path.name else "ras"
                variants.add(variant)
                subprocess.run(["node", "-e", harness, variant], input=code, text=True,
                               encoding="utf-8", check=True)
    print(path.name, count)
ET.parse(root / "configs/logcfg.xml")
assert variants == {"wmi", "ras"}, variants
for link in root.glob("playbooks/roles/*/files/*"):
    if link.is_symlink():
        assert link.resolve().is_file(), link
    elif link.is_file():
        assert (link.parent / link.read_text().strip()).is_file(), link
print("PASS templates")
