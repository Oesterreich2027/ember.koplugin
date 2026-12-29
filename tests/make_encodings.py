# Makes encodings.dat: 2 bytes (big-endian Unicode, 0 = none) per character, tables one after the other.
import sys
out=bytearray(); idx={}
def add(name,cells):
    idx[name]=(len(out),len(cells))
    for b in cells:
        try: u=b.decode(name)
        except UnicodeDecodeError: u=''
        out.extend((ord(u) if len(u)==1 and ord(u)<0x10000 else 0).to_bytes(2,'big'))
for n in ['cp1250','cp1251','cp1253','cp1254','cp1255','cp1256','cp1257','cp1258','cp874','koi8_r','koi8_u','iso8859_2','iso8859_5','iso8859_7','iso8859_15','cp866']:
    add(n,[bytes([i]) for i in range(128,256)])
for n,lo,hi in [('cp932',0x81,0xFC),('gbk',0x81,0xFE),('big5hkscs',0x81,0xFE),('cp949',0x81,0xFE)]:
    add(n,[bytes([a,b]) for a in range(lo,hi+1) for b in range(0x40,0xFF)])
open(sys.argv[1],'wb').write(out)
for k,v in idx.items(): print(k,v)
