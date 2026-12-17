import sys,re,html,urllib.request,urllib.parse,http.cookiejar,json
# usage: formpost.py configureType key=value ...   (login first with configureType=login); keeps cookies in /work/tmp/cj.py.txt
base='http://localhost:8080/metacat/admin'
cj=http.cookiejar.MozillaCookieJar('/work/tmp/cj.py.txt')
try: cj.load(ignore_discard=True)
except Exception: pass
op=urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
ct=sys.argv[1]; over=dict(a.split('=',1) for a in sys.argv[2:])
page=op.open(base+'?configureType='+ct).read().decode('utf-8','replace')
form=dict()
for m in re.finditer(r'<input\b([^>]*)>',page,re.S):
    a=m.group(1)
    n=re.search(r'name="([^"]*)"',a); 
    if not n: continue
    v=re.search(r'value="([^"]*)"',a,re.S)
    t=re.search(r'type="([^"]*)"',a)
    if t and t.group(1) in('button','submit'): continue
    if t and t.group(1) in('checkbox','radio') and 'checked' not in a: continue
    form[n.group(1)]=html.unescape(v.group(1)).strip() if v else ''
for m in re.finditer(r'<select\b[^>]*name="([^"]*)"[^>]*>(.*?)</select>',page,re.S):
    sel=re.search(r'<option[^>]*value="([^"]*)"[^>]*selected',m.group(2)) or re.search(r'<option[^>]*selected[^>]*value="([^"]*)"',m.group(2)) or re.search(r'<option[^>]*value="([^"]*)"',m.group(2))
    form[m.group(1)]=sel.group(1) if sel else ''
form.update(over); form['configureType']=ct; form['processForm']='true'
if ct=='login': form['loginAction']='Login'
r=op.open(base,urllib.parse.urlencode(form).encode()).read().decode('utf-8','replace')
cj.save(ignore_discard=True)
txt=re.sub(r'<[^>]*>','',re.sub(r'<script.*?</script>','',r,flags=re.S))
print('\n'.join([l.strip() for l in txt.splitlines() if l.strip()][:25]))
