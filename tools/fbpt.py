import sys,struct
for f in sys.argv[1:]:
    d=open(f,'rb').read()
    ver,lun,_,n=struct.unpack_from('<IIII',d,4)
    print(f'== {f}: FBPT v{ver} LUN{lun} {n} entries, disk guid {d[0x14:0x39].rstrip(b"\0").decode()}')
    for k in range(n):
        o=0x40+k*136
        sz,fl=struct.unpack_from('<QI',d,o)
        name=d[o+12:o+48].rstrip(b'\0').decode()
        fs=d[o+122:o+136].rstrip(b'\0').decode()
        print(f'  {name:22s} {sz/2**20:>10.1f} MiB  flags={fl:#x} {fs}')
