import base64,gzip
r=lambda p:open(p,'rb').read(); b=lambda x:base64.b64encode(x).decode()
safe=lambda s:s.decode('utf8').replace('</script','<\\/script').replace('//# sourceMappingURL','// ')
t=open('page.html').read()
m={'WASM':b(r('engine.opt.wasm.gz')),'PDFW':b(gzip.compress(r('node_modules/pdfjs-dist/build/pdf.worker.min.js'),9)),'PAKO':safe(r('node_modules/pako/dist/pako_inflate.min.js')),'UTIF':safe(r('node_modules/utif/UTIF.js')),'PDFJS':safe(r('node_modules/pdfjs-dist/build/pdf.min.js')),'APP':open('app.js').read(),'BATCH':open('batch.js').read()}
for k,v in m.items(): t=t.replace('@@'+k+'@@',v)
open('../Tarteesh in browser.html','w').write(t); print(len(t)>>10,'KB')
