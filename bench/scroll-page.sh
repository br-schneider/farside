D=/tmp/screenshare-bench; sleep 1
if [ "$1" = text ]; then
  python3 -c "
import random; random.seed(4); w='river stone lamp orbit cedar match paper quiet signal north amber glass turn window field copper'.split()
print('\n'.join(f'{i} '+' '.join(random.choices(w,k=random.randint(4,16))) for i in range(3000)))" > $D/scroll.txt
  open -n -a TextEdit $D/scroll.txt --args -ApplePersistenceIgnoreState YES; sleep 3; P=$(pgrep -nx TextEdit)
else
  X=''; [ "$1" = site ] && X='<div style="position:fixed;top:0;left:0;right:0;height:64px;background:#234;color:#fff;z-index:2;font-size:28px;padding:12px">Header that stays put, with some words in it</div><div style="position:fixed;top:88px;left:0;bottom:0;width:200px;background:#eee;padding:12px">'"$(for i in $(seq 1 30); do printf '<p>menu item %s</p>' $i; done)"'</div><style>body>h3,body>p{margin-left:180px}</style>'
  printf '%s' "$X" > $D/extra
  python3 -c "
import random; random.seed(5); w='river stone lamp orbit cedar match paper quiet signal north amber glass turn window field copper'.split()
print('<title>scroll test</title><body style=\"font:17px/1.5 -apple-system;max-width:900px;margin:40px auto\">'+open('/tmp/screenshare-bench/extra').read()+''.join(f'<h3>{i} '+' '.join(random.choices(w,k=4))+'</h3><p>'+' '.join(random.choices(w,k=random.randint(30,120)))+'</p>' for i in range(500)))" > $D/scroll.html
  [ "$1" = lin ] && cp $D/lin.html $D/scroll.html
  open -n -a "Google Chrome" --args --user-data-dir=$D/chrome --no-first-run --no-default-browser-check --use-mock-keychain --window-position=100,60 --window-size=1200,850 file://$D/scroll.html; sleep 5; P=$(pgrep -f "Google Chrome --user-data-dir=$D/chrome" | head -1); [ -n "$P" ] || P=$(pgrep -f "MacOS/Google Chrome.*$D/chrome" | head -1)
fi
echo $P > $D/pid; $D/winat $P; sleep 19; kill $P; sleep 1; rm -rf $D/extra $D/scroll.txt $D/scroll.html $D/chrome
