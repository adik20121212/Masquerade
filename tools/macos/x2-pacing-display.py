# Query-only CoreGraphics probe; no display config, permission, window, or capture.
import ctypes as c,json,sys
cg=c.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cf=c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
def bind(obj,n,out,*args):
    f=getattr(obj,n); f.argtypes=args; f.restype=out; return f
u=c.c_uint32; i=c.c_int32; p=c.c_void_p; q=c.c_bool
online=bind(cg,'CGGetOnlineDisplayList',i,u,c.POINTER(u),c.POINTER(u))
main=bind(cg,'CGMainDisplayID',u)
builtin=bind(cg,'CGDisplayIsBuiltin',q,u)
active=bind(cg,'CGDisplayIsActive',q,u)
mirror=bind(cg,'CGDisplayIsInMirrorSet',q,u)
copy=bind(cg,'CGDisplayCopyDisplayMode',p,u)
hz=bind(cg,'CGDisplayModeGetRefreshRate',c.c_double,p)
width=bind(cg,'CGDisplayModeGetPixelWidth',c.c_size_t,p)
height=bind(cg,'CGDisplayModeGetPixelHeight',c.c_size_t,p)
rel=bind(cf,'CFRelease',None,p)
n=u(); ids=(u*16)()
if online(16,ids,c.byref(n))!=0 or n.value>len(ids): sys.exit('invalid display inventory')
assert n.value==1,'expected one online display (built-in only)'
did=ids[0]
assert active(did) and builtin(did) and not mirror(did) and did==main(), 'configured display not active internal main'
mode=copy(did)
if not mode: sys.exit('no display mode')
try:
    r=hz(mode)
    assert 119.95 <= r <= 120.05, f'120Hz mode unverified: reported {r}'
    print(json.dumps({'display_id':did,'built_in':True,'active':True,'mirrored':False,
                      'mode_hz':r,'pixel_w':width(mode),'pixel_h':height(mode)},sort_keys=True))
finally: rel(mode)
