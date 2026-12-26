import zlib, struct
W=H=1024
# isometric cube faces as polygons: top, left, right + section plane line
def inside(px,py,poly):
    c=False; n=len(poly); j=n-1
    for i in range(n):
        xi,yi=poly[i]; xj,yj=poly[j]
        if ((yi>py)!=(yj>py)) and (px < (xj-xi)*(py-yi)/(yj-yi)+xi): c=not c
        j=i
    return c
top=[(512,170),(800,340),(512,510),(224,340)]
left=[(224,340),(512,510),(512,850),(224,680)]
right=[(512,510),(800,340),(800,680),(512,850)]
rows=[]
for y in range(H):
    row=bytearray([0])
    for x in range(W):
        # background vertical gradient dark blue
        r,g,b=18,24+int(30*y/H),48+int(40*y/H)
        if inside(x,y,left): r,g,b=37,99,235
        if inside(x,y,right): r,g,b=249,115,22
        if inside(x,y,top): r,g,b=34,197,94
        # magenta section cut line across middle
        if abs(y-510)<7 and 200<x<824: r,g,b=232,62,200
        row+=bytes((r,g,b,255))
    rows.append(bytes(row))
raw=b''.join(rows)
def chunk(t,d):
    c=struct.pack('>I',len(d))+t+d
    return c+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',W,H,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(raw,6))+chunk(b'IEND',b'')
open('CubelingPlus/Assets.xcassets/AppIcon.appiconset/icon-1024.png','wb').write(png)
print(len(png))
