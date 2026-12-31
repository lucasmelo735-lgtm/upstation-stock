"""Build the GitHub Pages entry and an optional single-file offline preview."""
from pathlib import Path
import base64, sys
r=Path(__file__).resolve().parent
t=(r/'src/template.html').read_text()
scripts=[('CONFIG','config.js'),('CORE','core.js'),('CATALOG','catalog.js'),('UI','ui.js')]
page=t.replace('<style>/*CSS*/</style>','<link rel="stylesheet" href="src/style.css">')
for key, filename in scripts:
    page=page.replace('<script>/*'+key+'*/</script>', '<script src="src/'+filename+'"></script>')
(r/'index.html').write_text(page)
if '--standalone' in sys.argv:
    for k,v in [('CSS','style.css'),*scripts]:
        t=t.replace('/*'+k+'*/',(r/'src'/v).read_text())
    t=t.replace('../assets/catalog-demo.jpg','data:image/jpeg;base64,'+base64.b64encode((r/'assets/catalog-demo.jpg').read_bytes()).decode())
    (r/'dist').mkdir(exist_ok=True)
    (r/'dist/UPStation_Stock_v0.3.0.html').write_text(t)
