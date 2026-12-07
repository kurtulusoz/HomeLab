from pathlib import Path
import ast, json, subprocess, yaml
root = Path(__file__).resolve().parents[1]
counts = {}
for p in sorted(root.rglob("*")):
    if not p.is_file() or ".git" in p.parts:
        continue
    suffix = p.suffix
    if suffix in (".yaml", ".yml") or p.name.endswith((".yaml.example", ".yml.example")):
        for doc in yaml.safe_load_all(p.read_text()):
            if isinstance(doc, dict) and doc.get("kind") == "Secret":
                raise ValueError(f"Secret object: {p.relative_to(root)}")
        kind = "YAML"
    elif suffix == ".json":
        json.loads(p.read_text()); kind = "JSON"
    elif suffix == ".py":
        ast.parse(p.read_text()); kind = "Python"
    elif suffix == ".sh":
        subprocess.run(["bash", "-n"], input=p.read_bytes(), check=True); kind = "Bash"
    else:
        continue
    counts[kind] = counts.get(kind, 0) + 1
print(counts)
