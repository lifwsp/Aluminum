import { build } from 'esbuild';
import { cp, mkdir, readdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';

const output = process.argv[2] || '.build/web';
await mkdir(output,{recursive:true});
const result = await build({
  entryPoints:['Web/editor.js'], outdir:output, entryNames:'[name]', chunkNames:'chunks/[name]-[hash]',
  bundle:true, splitting:true, format:'esm', target:'safari17', minify:true, metafile:true, legalComments:'none',
});
await cp('Web/index.html',path.join(output,'index.html'));
const licenseDir=path.join(output,'Licenses');
await mkdir(licenseDir,{recursive:true});
await cp('THIRD_PARTY_LICENSES.md',path.join(licenseDir,'THIRD_PARTY_LICENSES.md'));
const modules = new Set(Object.keys(result.metafile.inputs).flatMap(p => p.match(/^node_modules\/((?:@[^/]+\/)?[^/]+)\//)?.[1] || []));
for (const name of modules) {
  const dir=path.join('node_modules',name);
  for (const file of await readdir(dir)) {
    if (/^(licen[cs]e|copying|notice)(\.|$)/i.test(file)) {
      const license=await readFile(path.join(dir,file));
      await writeFile(path.join(licenseDir,`${name.replaceAll('/','-')}-${file}`),license);
    }
  }
}
console.log(`Web: ${Object.keys(result.metafile.outputs).length} outputs; ${modules.size} npm components`);
