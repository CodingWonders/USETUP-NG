# Inspects a registry hive file: base block fields and the structures the NT5 loader reads
import struct, sys, collections

def u32(b, o): return struct.unpack_from('<I', b, o)[0]
def i32(b, o): return struct.unpack_from('<i', b, o)[0]
def u16(b, o): return struct.unpack_from('<H', b, o)[0]

def inspect(path, walk=True):
    b = open(path, 'rb').read()
    print('==', path, len(b), 'bytes')
    print(' sig', b[0:4], 'seq', u32(b, 4), u32(b, 8), 'ver %d.%d' % (u32(b, 20), u32(b, 24)),
          'type', u32(b, 28), 'format', u32(b, 32), 'root', hex(u32(b, 36)), 'length', hex(u32(b, 40)),
          'cluster', u32(b, 44))
    x = 0
    for o in range(0, 508, 4): x ^= u32(b, o)
    print(' checksum stored', hex(u32(b, 508)), 'computed', hex(x))
    print(' flags@0x90', hex(u32(b, 0x90)), 'bytes 0x70..0xA8', b[0x70:0xA8].hex())
    if not walk: return
    base = 4096
    kinds = collections.Counter()
    off = base
    while off < len(b):
        if b[off:off + 4] != b'hbin': print(' bad hbin at', hex(off)); break
        size = u32(b, off + 8)
        c = off + 32
        while c < off + size:
            sz = i32(b, c)
            if sz == 0: print(' zero cell at', hex(c)); break
            if sz < 0:
                kinds[b[c + 4:c + 6]] += 1
            c += abs(sz)
        off += size
    print(' cell kinds', dict(kinds))

    def cell(o): return base + o + 4
    def key(o):
        c = cell(o)
        assert b[c:c + 2] == b'nk', ('not nk', hex(o), b[c:c + 2])
        flags = u16(b, c + 2)
        nsub = u32(b, c + 0x14); sublist = u32(b, c + 0x1C)
        nval = u32(b, c + 0x24); vlist = u32(b, c + 0x28)
        nlen = u16(b, c + 0x48)
        name = b[c + 0x4C:c + 0x4C + nlen]
        name = name.decode('latin-1') if flags & 0x20 else name.decode('utf-16-le')
        return dict(flags=flags, nsub=nsub, sublist=sublist, nval=nval, vlist=vlist, name=name)
    def subkeys(k):
        out = []
        def walklist(o):
            c = cell(o); t = b[c:c + 2]; n = u16(b, c + 2)
            if t in (b'lf', b'lh'):
                for i in range(n): out.append(u32(b, c + 4 + i * 8))
            elif t == b'li':
                for i in range(n): out.append(u32(b, c + 4 + i * 4))
            elif t == b'ri':
                for i in range(n): walklist(u32(b, c + 4 + i * 4))
        if k['nsub']: walklist(k['sublist'])
        return [(key(o)['name'], o) for o in out]
    def find(o, path):
        for part in path.split('\\'):
            m = [s for s in subkeys(key(o)) if s[0].lower() == part.lower()]
            if not m: return None
            o = m[0][1]
        return o
    def values(o):
        k = key(o); res = {}
        if not k['nval']: return res
        lc = cell(k['vlist'])
        for i in range(k['nval']):
            vc = cell(u32(b, lc + i * 4))
            nl = u16(b, vc + 2); dl = u32(b, vc + 4); doff = u32(b, vc + 8); t = u32(b, vc + 12); fl = u16(b, vc + 16)
            nm = b[vc + 20:vc + 20 + nl]
            nm = nm.decode('latin-1') if fl & 1 else nm.decode('utf-16-le')
            if dl & 0x80000000: data = struct.pack('<I', doff)[:dl & 0x7FFFFFFF]
            else: data = b[cell(doff):cell(doff) + dl]
            res[nm] = (t, data)
        return res
    root = u32(b, 36)
    rk = key(root)
    print(' root key', rk['name'], 'flags', hex(rk['flags']))
    print(' top keys', [s[0] for s in subkeys(rk)])
    sel = find(root, 'Select')
    if sel is not None:
        print(' Select', {k: (v[0], v[1].hex()) for k, v in values(sel).items()})
    for p in ('ControlSet001\\Control\\NLS\\CodePage', 'ControlSet001\\Control\\NLS\\Language', 'ControlSet001\\Control\\ServiceGroupOrder',
              'ControlSet001\\Control\\GroupOrderList', 'ControlSet001\\Services\\atapi', 'ControlSet001\\Control\\Session Manager'):
        o = find(root, p)
        if o is None: print(' MISSING', p); continue
        v = values(o)
        show = {k: (t, d[:24].hex()) for k, (t, d) in list(v.items())[:6]}
        print(' ', p, len(v), 'values', show)

for p in sys.argv[1:]:
    inspect(p, walk=not p.lower().endswith('.hiv') or True)
