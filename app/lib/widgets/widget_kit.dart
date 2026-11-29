/// The built-in kit every model-written ```widget gets (docs/CHAT_STYLE_PLAN.md §C). It keeps widgets in one
/// look, measured from ChatGPT's interactive blocks (docs/ui/chat-style-refs/INTERACTIVE_NOTES.md), and lets the
/// model write a slider simulation in a few lines:
///
///   const P = V.plot(null, {x: [0, 50], y: [0, 25], xLabel: 'x (m)', yLabel: 'y (m)'});
///   const speed = V.slider(null, {label: 'Launch speed', min: 5, max: 30, value: 20, unit: 'm/s', onInput: draw});
///
/// Documented for the model in server/verlium/rag.py (WIDGET_KIT); keep the two in step.
const widgetKitCss = r'''
#root>*+*{margin-top:12px}
.v-controls{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:12px 24px}
.v-slider{display:flex;flex-direction:column;gap:6px}
.v-slider .v-top{display:flex;justify-content:space-between;align-items:baseline;gap:8px}
.v-slider .v-name{color:var(--strong);font-size:14px;font-weight:600}
.v-slider .v-val{color:var(--strong);font-size:16px;font-weight:600;font-variant-numeric:tabular-nums}
.v-slider .v-ends{display:flex;justify-content:space-between;color:var(--muted);font-size:12px}
input[type=range].v-range{-webkit-appearance:none;appearance:none;width:100%;height:24px;margin:0;border-radius:999px;
  background:var(--track);outline:none;cursor:pointer}
input[type=range].v-range::-webkit-slider-thumb{-webkit-appearance:none;width:20px;height:20px;border-radius:50%;
  background:#fff;border:1px solid var(--border);box-shadow:0 1px 3px rgba(0,0,0,.35)}
input[type=range].v-range::-moz-range-thumb{width:20px;height:20px;border-radius:50%;background:#fff;border:1px solid var(--border)}
input[type=range].v-range:focus-visible{box-shadow:0 0 0 2px var(--primary)}
.v-stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:8px}
.v-stat{border:1px solid var(--border);border-radius:12px;padding:8px 12px}
.v-stat .v-name{display:block;color:var(--muted);font-size:13px;line-height:18px}
.v-stat .v-val{color:var(--strong);font-size:20px;line-height:28px;font-weight:600;font-variant-numeric:tabular-nums}
.v-panel{background:var(--inset);border-radius:12px;padding:12px;display:flex;flex-direction:column;gap:6px;text-align:center}
.v-panel .v-cap{color:var(--muted);font-size:13px}
.v-formula{color:var(--strong);font:17px/1.6 "Cambria Math","STIX Two Math","Times New Roman",serif;overflow-x:auto;white-space:nowrap}
.v-formula b,.v-formula .v-num{font-weight:700;color:var(--blue)}
.v-formula .katex{font-size:1.05em}
.v-legend{display:flex;flex-wrap:wrap;justify-content:center;gap:6px 16px;color:var(--muted);font-size:13px}
.v-legend span{display:inline-flex;align-items:center;gap:6px}
.v-legend i{display:inline-block;width:11px;height:11px;border-radius:3px}
.v-legend i.line{width:16px;height:3px;border-radius:2px}
.v-legend i.dot{border-radius:50%}
.v-note{color:var(--muted);font-size:13px}
.v-caption{color:var(--strong);opacity:.7;text-align:center;font:15px/1.5 Georgia,"Times New Roman",serif}
.v-bar{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.v-bar .v-grow{flex:1}
.v-btn{display:inline-flex;align-items:center;gap:6px;height:36px;padding:0 16px;border-radius:999px;font:500 14px/1 inherit;
  color:var(--strong);background:transparent;border:1px solid var(--border);cursor:pointer}
.v-btn:hover{background:var(--track)}
.v-btn.primary{background:var(--strong);color:var(--card);border-color:var(--strong)}
.v-btn.ghost{border-color:transparent;color:var(--muted)}
.v-btn:disabled{opacity:.4;cursor:default}
.v-icon{width:36px;padding:0;justify-content:center;border-color:transparent;font-size:16px}
.v-seg{display:inline-flex;gap:2px;padding:3px;border-radius:999px;background:var(--track)}
.v-seg button{height:30px;padding:0 14px;border:0;border-radius:999px;background:transparent;color:var(--muted);font:500 14px/1 inherit;cursor:pointer}
.v-seg button.on{background:var(--chip);color:var(--strong)}
.v-choice .v-name{color:var(--strong);font-size:14px;font-weight:600;margin-bottom:6px}
.v-steps-top{display:flex;justify-content:space-between;color:var(--muted);font-size:13px}
.v-segbar{display:flex;gap:4px;margin-top:6px}
.v-segbar i{flex:1;height:5px;border-radius:999px;background:var(--track)}
.v-segbar i.on{background:var(--blue)}
.v-step-title{color:var(--strong);font-size:18px;font-weight:600;margin-bottom:4px}
.v-plot-wrap{position:relative}
.v-plot{display:block;width:100%;height:auto;touch-action:none}
.v-plot .v-grid{stroke:var(--strong);stroke-opacity:.1;stroke-width:1;stroke-dasharray:4 4}
.v-plot .v-axis{stroke:var(--strong);stroke-opacity:.7;stroke-width:1.75}
.v-plot .v-tick{fill:var(--muted);font-size:12px}
.v-plot .v-lbl{fill:var(--strong);font-size:13px;font-weight:700;paint-order:stroke;stroke:var(--card);stroke-width:3px}
.v-quiz .v-q{color:var(--strong);font-weight:600;margin:4px 0 8px}
.v-quiz .v-opt{display:block;width:100%;text-align:left;border-radius:12px;margin:6px 0;padding:10px 14px;height:auto;line-height:1.4}
.v-quiz .v-opt.right{border-color:var(--green);color:var(--green)}
.v-quiz .v-opt.wrong{border-color:var(--red);color:var(--red)}
.v-quiz .v-why{color:var(--text);font-size:13px;margin:4px 0 10px}
''';

const widgetKitJs = r'''
(function(){
var post=function(n,v){try{window.flutter_inappwebview.callHandler(n,v)}catch(e){}};
var css=getComputedStyle(document.documentElement);
function cv(n){return css.getPropertyValue(n).trim()}
var NS='http://www.w3.org/2000/svg';
var V=window.V={};
V.color=function(n){return cv('--'+n)||n};
V.fmt=function(x,d){if(typeof x!=='number'||!isFinite(x))return String(x);d=d==null?2:d;
  var s=x.toFixed(d);if(d>0)s=s.replace(/\.?0+$/,'');if(s==='-0')s='0';return s.replace(/^-/,'−')};
V.status=function(t){post('status',t==null?'':String(t))};
V.el=function(tag,attrs){var e=document.createElement(tag);attrs=attrs||{};for(var k in attrs){
  if(k==='text')e.textContent=attrs[k];else if(k==='html')e.innerHTML=attrs[k];else if(k==='class')e.className=attrs[k];
  else if(k.slice(0,2)==='on')e.addEventListener(k.slice(2),attrs[k]);else e.setAttribute(k,attrs[k])}
  for(var i=2;i<arguments.length;i++){var c=arguments[i];if(c!=null)e.appendChild(typeof c==='string'?document.createTextNode(c):c)}
  return e};
function host(p){return typeof p==='string'?document.querySelector(p):(p||document.getElementById('root'))}
V.controls=function(parent){var d=V.el('div',{class:'v-controls'});host(parent).appendChild(d);return d};
V.button=function(parent,label,onclick,kind){var b=V.el('button',{class:'v-btn'+(kind?' '+kind:''),text:label,onclick:onclick});
  host(parent).appendChild(b);return b};

// Slider: bold label left, live value right, grey pill track with a white thumb; optional end labels.
V.slider=function(parent,o){o=o||{};parent=host(parent);
  if(!parent.classList.contains('v-controls')){var last=parent.lastElementChild;parent=last&&last.classList.contains('v-controls')?last:V.controls(parent)}
  var span=o.max-o.min;var step=o.step||(span>=10?1:span>=1?.1:.01);var digits=o.digits!=null?o.digits:(step>=1?0:step>=.1?1:2);
  var val=V.el('span',{class:'v-val'});var inp=V.el('input',{class:'v-range',type:'range',min:o.min,max:o.max,step:step,value:o.value!=null?o.value:o.min});
  var row=V.el('label',{class:'v-slider'},V.el('span',{class:'v-top'},V.el('span',{class:'v-name',text:o.label||''}),val),inp);
  if(o.ends)row.appendChild(V.el('span',{class:'v-ends'},V.el('span',{text:o.ends[0]}),V.el('span',{text:o.ends[1]})));
  parent.appendChild(row);
  function show(){val.textContent=V.fmt(+inp.value,digits)+(o.unit?(o.unit==='°'?'':' ')+o.unit:'')}
  inp.addEventListener('input',function(){show();o.onInput&&o.onInput(+inp.value)});show();
  return {input:inp,get value(){return +inp.value},set:function(x){inp.value=x;show()}}};

// Segmented choice: {label, options:['Left','Midpoint','Right'], value, onChange}.
V.choice=function(parent,o){var wrap=V.el('div',{class:'v-choice'});if(o.label)wrap.appendChild(V.el('div',{class:'v-name',text:o.label}));
  var seg=V.el('div',{class:'v-seg'});wrap.appendChild(seg);var cur=o.value!=null?o.value:o.options[0];var bs=[];
  o.options.forEach(function(opt){var b=V.el('button',{text:opt,onclick:function(){cur=opt;paint();o.onChange&&o.onChange(opt)}});bs.push(b);seg.appendChild(b)});
  function paint(){bs.forEach(function(b){b.classList.toggle('on',b.textContent===cur)})}paint();host(parent).appendChild(wrap);
  return {get value(){return cur},set:function(v){cur=v;paint()}}};

// Stat tiles: [{id, label, color}] → set(id, value, unit).
V.stats=function(parent,items){var d=V.el('div',{class:'v-stats'});host(parent).appendChild(d);var vals={};
  items.forEach(function(it){var v=V.el('span',{class:'v-val',text:'–'});if(it.color)v.style.color=V.color(it.color);vals[it.id||it.label]=v;
    d.appendChild(V.el('div',{class:'v-stat'},V.el('span',{class:'v-name',text:it.label}),v))});
  return {set:function(id,x,unit,d){var e=vals[id];if(e)e.textContent=(typeof x==='number'?V.fmt(x,d):x)+(unit?' '+unit:'')}}};

// Inset formula panel: set(html) or set([{caption, html}, …]); wrap live numbers in <b>.
V.formula=function(parent,html){var d=V.el('div',{class:'v-panel'});host(parent).appendChild(d);
  function set(h){d.innerHTML='';(Array.isArray(h)?h:[{html:h}]).forEach(function(r){if(r.caption)d.appendChild(V.el('div',{class:'v-cap',text:r.caption}));
    d.appendChild(V.el('div',{class:'v-formula',html:r.html||''}))})}
  if(html)set(html);return {set:set,el:d}};
V.caption=function(parent,text){var d=V.el('div',{class:'v-caption',text:text||''});host(parent).appendChild(d);
  return {set:function(t){d.textContent=t},el:d}};
V.note=function(parent,text){var d=V.el('div',{class:'v-note',text:text});host(parent).appendChild(d);return d};
V.legend=function(parent,items){var d=V.el('div',{class:'v-legend'});items.forEach(function(it){var sw=V.el('i',{class:it.shape||''});
  sw.style.background=V.color(it.color||'blue');d.appendChild(V.el('span',{},sw,it.label))});host(parent).appendChild(d);return d};

// Plot: maths coordinates mapped to an SVG. Redraw everything in one function and call it from the sliders.
V.plot=function(parent,o){o=o||{};var W=o.width||640,H=o.height||360,m={l:46,r:16,t:16,b:o.xLabel?50:34};
  var wrap=V.el('div',{class:'v-plot-wrap'});host(parent).appendChild(wrap);
  var svg=document.createElementNS(NS,'svg');svg.setAttribute('viewBox','0 0 '+W+' '+H);svg.setAttribute('class','v-plot');
  wrap.appendChild(svg);
  var P={svg:svg,wrap:wrap,x:o.x||[-5,5],y:o.y||[-5,5],W:W,H:H};
  P.sx=function(x){return m.l+(x-P.x[0])/(P.x[1]-P.x[0])*(W-m.l-m.r)};
  P.sy=function(y){return H-m.b-(y-P.y[0])/(P.y[1]-P.y[0])*(H-m.t-m.b)};
  P.ix=function(px){return P.x[0]+(px-m.l)/(W-m.l-m.r)*(P.x[1]-P.x[0])};
  P.iy=function(py){return P.y[0]+(H-m.b-py)/(H-m.t-m.b)*(P.y[1]-P.y[0])};
  function add(tag,a,cls){var e=document.createElementNS(NS,tag);for(var k in a)e.setAttribute(k,a[k]);if(cls)e.setAttribute('class',cls);
    (P.layer||svg).appendChild(e);return e}
  P.add=add;
  function nice(span){var r=Math.pow(10,Math.floor(Math.log10(span/6)));var n=span/6/r;return (n<1.5?1:n<3.5?2:n<7.5?5:10)*r}
  P.axes=function(){var dx=o.xStep||nice(P.x[1]-P.x[0]),dy=o.yStep||nice(P.y[1]-P.y[0]);
    var x0=Math.max(P.x[0],Math.min(0,P.x[1])),y0=Math.max(P.y[0],Math.min(0,P.y[1]));
    var xl=o.xTicks||function(v){return V.fmt(v,3)},yl=o.yTicks||function(v){return V.fmt(v,3)};
    for(var x=Math.ceil(P.x[0]/dx-1e-9)*dx;x<=P.x[1]+1e-9;x+=dx){if(o.grid!==false)add('line',{x1:P.sx(x),x2:P.sx(x),y1:P.sy(P.y[0]),y2:P.sy(P.y[1])},'v-grid');
      if(Math.abs(x)>1e-9||x0!==0)add('text',{x:P.sx(x),y:P.sy(P.y[0])+18,'text-anchor':'middle'},'v-tick').textContent=xl(x)}
    for(var y=Math.ceil(P.y[0]/dy-1e-9)*dy;y<=P.y[1]+1e-9;y+=dy){if(o.grid!==false)add('line',{x1:P.sx(P.x[0]),x2:P.sx(P.x[1]),y1:P.sy(y),y2:P.sy(y)},'v-grid');
      if(Math.abs(y)>1e-9||y0!==0)add('text',{x:m.l-8,y:P.sy(y)+4,'text-anchor':'end'},'v-tick').textContent=yl(y)}
    add('line',{x1:P.sx(P.x[0]),x2:P.sx(P.x[1]),y1:P.sy(y0),y2:P.sy(y0)},'v-axis');
    add('line',{x1:P.sx(x0),x2:P.sx(x0),y1:P.sy(P.y[0]),y2:P.sy(P.y[1])},'v-axis');
    if(o.xLabel)add('text',{x:(P.sx(P.x[0])+P.sx(P.x[1]))/2,y:H-6,'text-anchor':'middle'},'v-lbl').textContent=o.xLabel;
    if(o.yLabel)add('text',{x:P.sx(x0)+8,y:m.t+12},'v-lbl').textContent=o.yLabel};
  // Curves, dots and labels go in a layer clipped to the plot area; the axes and ticks stay outside it.
  var cid='vclip'+Math.random().toString(36).slice(2);
  function layer(){P.layer=null;var d=add('defs',{});var cp=document.createElementNS(NS,'clipPath');cp.setAttribute('id',cid);
    var r=document.createElementNS(NS,'rect');r.setAttribute('x',m.l-8);r.setAttribute('y',m.t-8);r.setAttribute('width',W-m.l-m.r+16);
    r.setAttribute('height',H-m.t-m.b+16);cp.appendChild(r);d.appendChild(cp);P.layer=add('g',{'clip-path':'url(#'+cid+')'})}
  P.clear=function(){while(svg.firstChild)svg.removeChild(svg.firstChild);P.layer=null;P.axes();layer()};
  function stroke(op,def){op=op||{};return {stroke:V.color(op.color||def||'blue'),'stroke-width':op.width||3,fill:'none',
    'stroke-dasharray':op.dash===true?'5 5':(op.dash||''),'stroke-linecap':'round','stroke-linejoin':'round','stroke-opacity':op.opacity||1}}
  P.path=function(pts,op){op=op||{};if(!pts.length)return null;var d=pts.map(function(p,i){return (i?'L':'M')+P.sx(p[0]).toFixed(1)+' '+P.sy(p[1]).toFixed(1)}).join('');
    if(op.fill){var base=P.sy(Math.max(P.y[0],Math.min(0,P.y[1])));add('path',{d:d+'L'+P.sx(pts[pts.length-1][0])+' '+base+'L'+P.sx(pts[0][0])+' '+base+'Z',
      fill:V.color(op.fill===true?(op.color||'blue'):op.fill),'fill-opacity':op.fillOpacity||.26,stroke:'none'})}
    return add('path',Object.assign(stroke(op),{d:d}))};
  P.fn=function(f,op){op=op||{};var a=op.from!=null?op.from:P.x[0],b=op.to!=null?op.to:P.x[1],n=op.samples||240,pts=[];
    for(var i=0;i<=n;i++){var x=a+(b-a)*i/n,y=f(x);if(isFinite(y))pts.push([x,y])}return P.path(pts,op)};
  P.line=function(x1,y1,x2,y2,op){op=Object.assign({width:1.5,color:'muted'},op||{});return add('line',Object.assign(stroke(op),{x1:P.sx(x1),y1:P.sy(y1),x2:P.sx(x2),y2:P.sy(y2)}))};
  P.arrow=function(x1,y1,x2,y2,op){op=op||{};var c=V.color(op.color||'red'),g=add('g',{});var X1=P.sx(x1),Y1=P.sy(y1),X2=P.sx(x2),Y2=P.sy(y2);
    var a=Math.atan2(Y2-Y1,X2-X1),h=op.head||10;var l=document.createElementNS(NS,'line');
    [['x1',X1],['y1',Y1],['x2',X2-Math.cos(a)*h*.6],['y2',Y2-Math.sin(a)*h*.6],['stroke',c],['stroke-width',op.width||2.5],['stroke-linecap','round']].forEach(function(k){l.setAttribute(k[0],k[1])});
    if(op.dash)l.setAttribute('stroke-dasharray','5 5');g.appendChild(l);
    var hd=document.createElementNS(NS,'path');hd.setAttribute('d','M'+X2+' '+Y2+'L'+(X2-h*Math.cos(a-.42))+' '+(Y2-h*Math.sin(a-.42))+'L'+(X2-h*Math.cos(a+.42))+' '+(Y2-h*Math.sin(a+.42))+'Z');
    hd.setAttribute('fill',c);g.appendChild(hd);
    if(op.label){var t=document.createElementNS(NS,'text');t.setAttribute('x',(X1+X2)/2+(op.dx||8));t.setAttribute('y',(Y1+Y2)/2+(op.dy||-8));
      t.setAttribute('fill',c);t.setAttribute('font-size','13');t.setAttribute('font-weight','600');t.textContent=op.label;g.appendChild(t)}return g};
  P.rect=function(x,y,w,h,op){op=op||{};var c=V.color(op.color||'blue');return add('rect',{x:P.sx(Math.min(x,x+w)),y:P.sy(Math.max(y,y+h)),
    width:Math.abs(P.sx(x+w)-P.sx(x)),height:Math.abs(P.sy(y+h)-P.sy(y)),fill:c,'fill-opacity':op.opacity!=null?op.opacity:.26,stroke:c,'stroke-width':op.width||1})};
  P.text=function(x,y,s,op){op=op||{};var t=add('text',{x:P.sx(x)+(op.dx||0),y:P.sy(y)+(op.dy||0),'text-anchor':op.anchor||'start',
    'font-size':op.size||13,'font-weight':op.weight||600,fill:V.color(op.color||'text'),'paint-order':'stroke',stroke:cv('--card'),'stroke-width':3});t.textContent=s;return t};
  P.dot=function(x,y,op){op=op||{};var c=add('circle',{cx:P.sx(x),cy:P.sy(y),r:op.r||6,fill:V.color(op.color||'blue'),
    stroke:op.ring===false?'none':(op.ring||cv('--card')),'stroke-width':op.ringWidth||1.5});
    if(op.label)P.text(x,y,op.label,{dx:10,dy:-10,color:op.color||'blue'});
    if(op.onDrag){c.style.cursor='grab';c.setAttribute('r',(op.r||7)+1);c.setAttribute('stroke','#fff');c.setAttribute('stroke-width',2);
      c.addEventListener('pointerdown',function(e){e.preventDefault();
      var pt=svg.createSVGPoint();function mv(ev){pt.x=ev.clientX;pt.y=ev.clientY;var q=pt.matrixTransform(svg.getScreenCTM().inverse());
        op.onDrag(Math.max(P.x[0],Math.min(P.x[1],P.ix(q.x))),Math.max(P.y[0],Math.min(P.y[1],P.iy(q.y))))}
      function up(){window.removeEventListener('pointermove',mv);window.removeEventListener('pointerup',up)}
      window.addEventListener('pointermove',mv);window.addEventListener('pointerup',up)})}
    return c};
  P.axes();layer();return P};

// Animation in real time: t runs 0→1 over `duration` seconds (a number or a function, e.g. the flight time),
// loops by default with a short hold at the end, and starts on its own. A round Pause/Play button sits at the
// bottom-right of the plot it's given (or in a bar). onFrame(t) redraws; call restart() when an input changes.
V.play=function(parent,o){o=o||{};var t=0,on=false,last=0,hold=0;var loop=o.loop!==false;
  var dur=function(){var d=typeof o.duration==='function'?o.duration():o.duration;return Math.max(.2,d||3)};
  var btn=V.el('button',{class:'v-btn v-icon','aria-label':'Pause animation',onclick:function(){on?api.pause():api.play()}});
  var p=parent&&parent.wrap?parent:null;
  if(p){btn.style.position='absolute';btn.style.right='4px';btn.style.top='0';p.wrap.appendChild(btn)}
  else{var bar=V.el('div',{class:'v-bar'});host(parent).appendChild(bar);bar.appendChild(btn)}
  function icon(){btn.textContent=on?'❚❚':'▶';btn.setAttribute('aria-label',on?'Pause animation':'Play animation')}
  function frame(ts){if(!on)return;var dt=last?(ts-last)/1000:0;last=ts;
    if(hold>0){hold-=dt;if(hold<=0)t=0}else{t+=dt/dur();if(t>=1){t=1;if(loop)hold=o.hold!=null?o.hold:.5;else{on=false;icon()}}}
    o.onFrame&&o.onFrame(t);if(on)requestAnimationFrame(frame)}
  var api={play:function(){if(on)return;on=true;if(t>=1)t=0;last=0;icon();requestAnimationFrame(frame)},
    pause:function(){on=false;icon()},restart:function(){t=0;hold=0;last=0;o.onFrame&&o.onFrame(0);if(!on)api.play()},
    get t(){return t},button:btn};
  icon();o.onFrame&&o.onFrame(0);if(o.autoplay!==false)setTimeout(api.play,300);return api};

// Step-through: "Step i of n · x% complete", a segmented progress bar, the step panel, Previous / Reset / Next.
V.stepper=function(parent,steps,render){parent=host(parent);var n=steps.length;
  var top=V.el('div',{class:'v-steps-top'});var lt=V.el('span'),rt=V.el('span');top.appendChild(lt);top.appendChild(rt);
  var segs=V.el('div',{class:'v-segbar'});for(var k=0;k<n;k++)segs.appendChild(V.el('i'));
  var head=V.el('div',{},top,segs);parent.appendChild(head);
  var panel=V.el('div');parent.appendChild(panel);
  var bar=V.el('div',{class:'v-bar'});parent.appendChild(bar);var i=0;
  var prev=V.button(bar,'‹ Previous',function(){go(i-1)});bar.appendChild(V.el('span',{class:'v-grow'}));
  V.button(bar,'↺ Reset',function(){go(0)},'ghost');bar.appendChild(V.el('span',{class:'v-grow'}));
  var next=V.button(bar,'Next ›',function(){go(i+1)},'primary');
  function go(k){i=Math.max(0,Math.min(n-1,k));panel.innerHTML='';
    var s=steps[i];if(s&&s.title)panel.appendChild(V.el('div',{class:'v-step-title',text:s.title}));
    if(s&&s.text)panel.appendChild(V.el('div',{text:s.text}));
    render&&render(i,s,panel);prev.disabled=i===0;next.disabled=i===n-1;
    lt.textContent='Step '+(i+1)+' of '+n;rt.textContent=Math.round((i+1)/n*100)+'% complete';
    Array.prototype.forEach.call(segs.children,function(c,j){c.classList.toggle('on',j<=i)});V.status('Step '+(i+1)+' of '+n)}
  go(0);return {go:go,get index(){return i}}};

// Quiz: [{q, options:[...], answer: index, explain}] with "k/n answered" and a reset.
V.quiz=function(parent,qs){parent=host(parent);var wrap=V.el('div',{class:'v-quiz'});parent.appendChild(wrap);
  function build(){wrap.innerHTML='';var done=0,right=0;V.status('0/'+qs.length+' answered');
    qs.forEach(function(q,qi){wrap.appendChild(V.el('div',{class:'v-q',text:(qi+1)+'. '+q.q}));var opts=[];var why=V.el('div',{class:'v-why'});
      var box=V.el('div');
      q.options.forEach(function(o,oi){var b=V.el('button',{class:'v-btn v-opt',text:o,onclick:function(){if(box.dataset.done)return;
        box.dataset.done=1;done++;if(oi===q.answer)right++;opts.forEach(function(x,xi){if(xi===q.answer)x.classList.add('right')});
        if(oi!==q.answer)b.classList.add('wrong');if(q.explain)why.textContent=q.explain;
        V.status(done+'/'+qs.length+' answered'+(done===qs.length?' · '+right+' correct':''))}});opts.push(b);box.appendChild(b)});
      wrap.appendChild(box);wrap.appendChild(why)});
    var bar=V.el('div',{class:'v-bar'});wrap.appendChild(bar);V.button(bar,'↺ Reset',build,'ghost')}
  build()};
})();
''';
