// Gera o editor sem internet para dentro do app do iPhone.
import {build} from 'esbuild';import fs from 'fs';
let h=fs.readFileSync('web/index.html','utf8');const m=h.match(/<script type="module">([\s\S]*?)<\/script><\/body>/);
fs.writeFileSync('.m.js',m[1]);await build({entryPoints:['.m.js'],bundle:true,minify:true,format:'iife',target:'safari16',outfile:'.o.js',alias:{'three/addons':'three/examples/jsm'}});
const s=f=>fs.readFileSync(f,'utf8').replace(/<\/script/gi,'<\\/script');
h=h.replace(/<script type="importmap">[\s\S]*?<\/script>/,'').replace(m[0],()=>`<script>${s('node_modules/jspdf/dist/jspdf.umd.min.js')}</script><script>${s('.o.js')}</script></body>`).replace(/<link href="https:\/\/fonts[^>]*>/,'');
fs.mkdirSync('ios/Recursos',{recursive:true});fs.writeFileSync('ios/Recursos/editor.html',h);console.log('editor.html',h.length);
