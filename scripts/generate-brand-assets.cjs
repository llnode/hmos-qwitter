// Render the project's vector launcher artwork. Requires @resvg/resvg-js.
const fs = require('node:fs');
const path = require('node:path');
const { Resvg } = require('@resvg/resvg-js');
const root = path.resolve(__dirname, '..');
const design = path.join(root, 'design/launcher-icons');
const outline = 'M454 98C550 98 629 126 698 166C714 176 725 174 742 162C774 140 802 132 824 133C893 133 934 191 932 269L914 787C912 875 865 922 789 922C710 922 660 889 655 814L652 794C651 781 647 777 635 782C574 807 513 820 452 820C244 820 85 667 85 460C85 258 250 98 454 98ZM452 265C344 265 257 351 257 460C257 568 344 656 452 656C560 656 648 568 648 460C648 351 560 265 452 265Z';
const palette = {
  app_icon: ['#081426','#050B17','#42C8FF','#137CFF','#0754D3'],
  app_icon_twitter_blue: ['#081426','#050B17','#42C8FF','#137CFF','#0754D3'],
  app_icon_sky: ['#07334B','#061723','#B0F4FF','#42C8F6','#158CC6'],
  app_icon_midnight: ['#172342','#080D1D','#A2C9FF','#5E8FFF','#3456C5'],
  app_icon_jade: ['#0A302C','#061815','#B5F5D9','#59D5B1','#218F7B'],
  app_icon_matcha: ['#2B3524','#111B13','#E1EFBE','#B1D78B','#789D63'],
  app_icon_lavender: ['#28223F','#110E20','#E6DCFF','#B59BF5','#8170C3'],
  app_icon_coral: ['#3F212B','#1B0C13','#FFD4CF','#FF9B92','#D6636B'],
  app_icon_amber: ['#382A16','#160F08','#FFE7AA','#E7B967','#B47B32'],
  app_icon_plum: ['#342137','#160E1C','#EED1EE','#CF91CC','#985C9D'],
  app_icon_silver: ['#27313A','#0C131B','#F1F6FC','#B7C7D7','#7C92A9'],
  app_icon_ink: ['#1D2632','#060B12','#E2EDFC','#91A6C0','#586F89'],
  app_icon_ivory: ['#EEECE4','#D9D9D0','#5C7390','#344E6E','#1B314C']
};
for (const [name, c] of Object.entries(palette)) {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>
  <radialGradient id="tile" cx=".24" cy=".12" r="1"><stop stop-color="${c[0]}"/><stop offset="1" stop-color="${c[1]}"/></radialGradient>
  <linearGradient id="blue" x1=".08" y1="0" x2=".85" y2="1"><stop stop-color="${c[2]}"/><stop offset=".46" stop-color="${c[3]}"/><stop offset="1" stop-color="${c[4]}"/></linearGradient>
  <linearGradient id="fold" x1=".2" y1=".2" x2=".8" y2="1"><stop stop-color="${c[2]}" stop-opacity=".12"/><stop offset="1" stop-color="${c[2]}" stop-opacity=".42"/></linearGradient>
  <clipPath id="q"><path d="${outline}" clip-rule="evenodd"/></clipPath>
</defs>
<rect width="1024" height="1024" rx="232" fill="url(#tile)"/>
<path d="${outline}" fill="url(#blue)" fill-rule="evenodd"/>
<g clip-path="url(#q)"><path d="M110 640C300 868 576 790 940 545L954 950H92Z" fill="url(#fold)"/></g>
<path d="${outline}" fill="none" stroke="${c[2]}" stroke-opacity=".18" stroke-width="1.5"/>
</svg>\n`;
  fs.writeFileSync(path.join(design, name + '.svg'), svg);
  const png = new Resvg(svg).render().asPng();
  for (const media of ['AppScope/resources/base/media','entry/src/main/resources/base/media']) fs.writeFileSync(path.join(root,media,name + '.png'),png);
}
fs.writeFileSync(path.join(root,'entry/src/main/resources/base/media/qwitter_mark.svg'),`<svg xmlns="http://www.w3.org/2000/svg" width="848" height="824" viewBox="85 98 849 824"><path d="${outline}" fill="#000000" fill-rule="evenodd"/></svg>\n`);
