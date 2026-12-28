const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {wallpaperSettings,paintWallpaper} = require('../Resources/CodexUsageBadge/agent.cjs');
test('wallpaper is opt-in, bounded and accepts only the two fixed image paths', t => {
  const folder = fs.mkdtempSync(path.join(require('node:os').tmpdir(),'monitor-art-'));
  t.after(()=>fs.rmSync(folder,{recursive:true,force:true}));
  const preset = path.resolve(__dirname,'../Resources/AlmondBlossom.jpg');
  const read = ()=>wallpaperSettings(folder,preset);
  const write = s=>fs.writeFileSync(path.join(folder,'settings.json'),JSON.stringify(s));
  assert.equal(read(),null);
  write({enabled:false}); assert.equal(read(),null);
  write({enabled:true,transparency:111,blur:-8,file:'/tmp/ignored'});
  assert.equal(read().file,preset); assert.equal(read().blur,0); assert.equal(read().transparency,100);
  write({enabled:true,custom:true}); assert.equal(read(),null);
  const custom = path.join(folder,'custom.jpg');
  fs.symlinkSync(preset,custom); assert.equal(read(),null);
  fs.unlinkSync(custom); fs.copyFileSync(preset,custom); assert.equal(read().file,custom);
  const old = read().key; fs.appendFileSync(custom,'x'); assert.notEqual(read().key,old);
});
test('sliders reuse the stylesheet and disabling removes only the wallpaper', t=>{
  let sheet;
  global.document = {getElementById:id=>sheet?.id===id?sheet:null,head:{append:s=>sheet=s},
    createElement:()=>({dataset:{},sheet:{cssRules:[{style:{}}]},remove(){sheet=null}})};
  t.after(()=>delete global.document);
  assert.equal(paintWallpaper('a',null,84,2),false);
  paintWallpaper('a','AAAA',84,2);
  const initial=sheet;
  assert.equal(sheet.sheet.cssRules[0].style.opacity,'0.16');
  assert.match(sheet.textContent,/pointer-events:none/);
  paintWallpaper('a',null,60,9); assert.equal(sheet,initial);
  assert.equal(sheet.sheet.cssRules[0].style.filter,'blur(9px)');
  paintWallpaper(null); assert.equal(sheet,null);
});
