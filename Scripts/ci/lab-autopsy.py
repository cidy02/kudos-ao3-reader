import pathlib, re, subprocess, sys
sys.path.insert(0, "Scripts/ci")
import results
root = pathlib.Path(sys.argv[1])
for log in root.rglob("*.log"):
    lines = log.read_text(errors="replace").splitlines()
    print("==", log.name, len(lines))
    for number, line in enumerate(lines):
        if re.search(r"Restarting after|Fatal error|terminating due|SIG[A-Z]{3,}|crashed", line):
            print("--", number)
            print("\n".join(l[:260] for l in lines[max(0, number - 25):number + 6]))
files = [p for p in root.rglob("*") if p.is_file()]
print(len(files), sorted({p.suffix for p in files})[:20])
for path in files:
    data = path.read_bytes()
    if data[:4] == b"\x28\xb5\x2f\xfd":
        data = subprocess.run(["zstd", "-dcq"], input=data, capture_output=True).stdout
    if b"faultingThread" in data:
        text = data.decode(errors="replace")
        print("== crash report", path.name, len(text))
        try:
            print(results.crash_story(text[text.index("{"):]))
        except Exception as error:
            print(repr(error), text[:3000])
    elif b"Exception Type" in data and b"Thread" in data:
        print("== older crash report", path.name)
        print(data.decode(errors="replace")[:6000])
