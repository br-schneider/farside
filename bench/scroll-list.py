import random,sys
random.seed(3); w='Fix login flow on mobile Add retry to billing webhook Update onboarding copy Investigate slow query Polish empty state Remove old flag'.split()
dark=sys.argv[1]=='dark'
bg,fg,dim,side,head=('#101113','#d6d7da','#6b6f76','#090a0b','#17181b') if dark else ('#ffffff','#23252a','#8a8f98','#f5f5f6','#f4f5f8')
rows=''
for g in range(12):
    rows+=f'<div class=g>Group {g} <span>{random.randint(3,30)}</span></div>'
    for i in range(random.randint(8,25)):
        rows+=f'<div class=r><span class=d>--- ENG-{random.randint(100,2999)}</span> o {" ".join(random.choices(w,k=random.randint(3,9)))}<span class=e>{random.choice(["Bug","Feature","Improvement"])} &nbsp; Dec {random.randint(1,28)}</span></div>'
print(f'''<style>body{{margin:0;font:13px -apple-system;background:{side};color:{fg};overflow:hidden}}#s{{position:fixed;left:0;top:0;bottom:0;width:240px;padding:12px;box-sizing:border-box;color:{dim}}}#s p{{margin:12px 0}}
#h{{position:fixed;left:248px;right:8px;top:8px;height:44px;background:{bg};line-height:44px;padding-left:20px}}#l{{position:fixed;left:248px;right:8px;top:52px;bottom:8px;overflow:auto;background:{bg}}}
.g{{position:sticky;top:0;height:36px;line-height:36px;background:{head};padding-left:20px}}.r{{height:44px;line-height:44px;padding:0 20px;white-space:nowrap;overflow:hidden}}.d{{color:{dim}}}.e{{float:right;color:{dim}}}</style>
<div id=s>{"".join(f"<p>Sidebar entry {i}</p>" for i in range(18))}</div><div id=h>Active issues</div><div id=l>{rows}</div><script>document.getElementById('l').scrollTop=+location.hash.slice(1)</script>''')
