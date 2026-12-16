"""Remove upstream crash-time shell/GDB spawning from our pinned CLI build."""
from pathlib import Path
import sys

p = Path(sys.argv[1])
source = p.read_text(encoding="utf-8")
start = source.index("void showStacktrace() {")
end = source.index("// Function to trim leading and trailing whitespace", start)
old = source[start:end]
assert 'system("which gdb > /dev/null 2>&1")' in old and "system(cmd.c_str());" in old
replacement = '''// Modified by VideoRepair Offline, 2026-12-15: never launch a shell/debugger.
void showStacktrace() {
    cerr << "External debugger disabled in offline build." << endl;
}

'''
p.write_text(source[:start] + replacement + source[end:], encoding="utf-8")
