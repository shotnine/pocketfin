"""Checks every Pocketfin response against the models in a jellyfin-sdk-kotlin checkout (what Android TV and Wholphin decode with).
Usage: PF_PASSWORD=secret pocketfin-dev <media> 8097 &  python3 validate.py <sdk checkout> http://127.0.0.1:8097"""
import re,sys,json,uuid,glob,urllib.request,urllib.error,os
sdk,base=sys.argv[1:3]
G=sdk+'/jellyfin-model/src/commonMain/kotlin-generated/org/jellyfin/sdk/model/api/'
C={};E={}
for f in glob.glob(G+'*.kt'):
    t=re.sub(r'/\*.*?\*/','',open(f).read(),flags=re.S); n=os.path.basename(f)[:-3]
    if re.search(r'enum class '+n,t): E[n]=set(re.findall(r'@SerialName\("([^"]*)"\)',t))
    m=re.search(r'data class '+n+r'\(',t)
    if m: C[n]=[(a,ty.strip(),d!='') for a,ty,d in re.findall(r'@SerialName\("([^"]*)"\)[^@]*?va[lr] `?\w+`?: ([^=\n]*?)(?: = ([^\n]*))?,?\n',t[m.end():])]
print(len(C),'models',len(E),'enums')
errs={}
def bad(p,m): errs.setdefault(re.sub(r'\[\d+\]','[]',p)+': '+m,0)
def chk(v,ty,p):
    if ty.endswith('?'):
        if v is None: return
        ty=ty[:-1]
    if v is None: return bad(p,'null for '+ty)
    m=re.match(r'(List|Set|Collection)<(.*)>$',ty)
    if m:
        if not isinstance(v,list): return bad(p,'not a list')
        for i,x in enumerate(v): chk(x,m[2],f'{p}[{i}]')
        return
    m=re.match(r'Map<(\w+), (.*)>$',ty)
    if m:
        if not isinstance(v,dict): return bad(p,'not a map')
        for k,x in v.items():
            chk(k,m[1],p+'.key'); chk(x,m[2],p+'.*')
        return
    if ty in('UUID',):
        try: assert isinstance(v,str); uuid.UUID(v)
        except Exception: bad(p,f'bad UUID {v!r}')
    elif ty=='DateTime':
        if not(isinstance(v,str) and re.match(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)?$',v)): bad(p,f'bad date {v!r}')
    elif ty in('Int','Long'):
        if isinstance(v,bool) or not isinstance(v,int) or(ty=='Int' and abs(v)>2**31-1): bad(p,f'bad {ty} {v!r}')
    elif ty in('Float','Double'):
        if isinstance(v,bool) or not isinstance(v,(int,float)): bad(p,f'bad {ty} {v!r}')
    elif ty=='Boolean':
        if not isinstance(v,bool): bad(p,f'bad bool {v!r}')
    elif ty=='String':
        if not isinstance(v,(str,int,float)): bad(p,f'bad string {v!r}')
    elif ty in E:
        if v not in E[ty]: bad(p,f'unknown {ty} value {v!r}')
    elif ty in C:
        if not isinstance(v,dict): return bad(p,'not an object')
        for a,t2,d in C[ty]:
            if a in v: chk(v[a],t2,p+'.'+a)
            elif not d: bad(p,'MISSING required '+a+' in '+ty)
    else: skipped.add(ty)
skipped=set()
tok=''
def call(meth,path,body=None):
    r=urllib.request.Request(base+path,method=meth,data=None if body is None else json.dumps(body).encode(),headers={'Content-Type':'application/json','Authorization':f'MediaBrowser Client="val", Device="val", DeviceId="val-{os.path.basename(sdk)}", Version="1", Token="{tok}"'})
    try:
        with urllib.request.urlopen(r,timeout=10) as x: return x.status,x.read(),x.headers.get('content-type','')
    except urllib.error.HTTPError as e: return e.code,b'',''
s,b,_=call('POST','/Users/AuthenticateByName',{'Username':'admin','Pw':'secret'}); a=json.loads(b); chk(a,'AuthenticationResult','Auth'); tok=a['AccessToken']; uid=a['User']['Id']
allitems=json.loads(call('GET','/Items?recursive=true&fields=MediaSources,MediaStreams,Path')[1])['Items']+json.loads(call('GET','/UserViews')[1])['Items']
one={}
for i in allitems: one.setdefault(i['Type'],i['Id'])
print('item types',list(one))
nf=[];n=0
for f in glob.glob(sdk+'/jellyfin-api/src/commonMain/kotlin-generated/org/jellyfin/sdk/api/operations/*.kt'):
    t=open(f).read()
    for ty,path in re.findall(r'api\.`?get`?<(.+?)>\("([^"]+)"',t):
        if ty in('ByteReadChannel','Unit','ByteArray') : continue
        ids=list(one.values()) if re.search(r'\{(itemId|seriesId|id|videoId)\}',path) else [None]
        for i in ids:
            p=re.sub(r'\{userId\}',uid,path); p=re.sub(r'\{displayPreferencesId\}','usersettings',p); p=re.sub(r'\{(itemId|seriesId|id|videoId)\}',i or '',p)
            p=re.sub(r'\{\w+\}','x',p)
            q='?userId='+uid+('&client=emby&recursive=true&fields=MediaSources,MediaStreams,Overview&searchTerm=a' if 'Search' in p else '&client=emby&fields=MediaSources,MediaStreams,Overview')
            st,b,ct=call('GET',p+q); n+=1
            if st!=200:
                nf.append(f'{st} {path} {ty}'); continue
            if ty=='String' : continue
            try: v=json.loads(b)
            except Exception: bad(path,'not JSON'); continue
            chk(v,ty,path)
for i in allitems:
    if i.get('MediaType') in('Video','Audio'):
        s,b,_=call('POST','/Items/'+i['Id']+'/PlaybackInfo',{}); chk(json.loads(b),'PlaybackInfoResponse','PlaybackInfo')
        for s_ in ('/UserFavoriteItems/','/UserPlayedItems/'):
            for m in('POST','DELETE'):
                s,b,_=call(m,s_+i['Id'],{}); chk(json.loads(b),'UserItemDataDto',s_)
for q in ('/Items?recursive=true','/Items','/Items/Latest','/UserItems/Resume','/Shows/NextUp'):
    s,b,_=call('GET',q); v=json.loads(b); chk(v,'List<BaseItemDto>' if q.endswith('Latest') else 'BaseItemDtoQueryResult',q)
print(n,'GETs; ERRORS',len(errs)); print('\n'.join(errs)); print('types not checked',skipped)
print('NOT 200:'); print('\n'.join(sorted(set(nf))))
