/* 설명서 크기 맞춤: 인쇄는 A4 한 장에, 휴대폰은 화면 너비에 맞게 줄임 */
(function(){var p=document.querySelector('.page');if(!p)return;
  function fit(){var r=document.documentElement.style,h=p.scrollHeight;
    r.setProperty('--fit',Math.min(1,1123/h).toFixed(4));
    r.setProperty('--scr',Math.min(1,document.documentElement.clientWidth/794).toFixed(4))}
  fit();addEventListener('load',fit);addEventListener('resize',fit);addEventListener('beforeprint',fit);
  if(document.fonts&&document.fonts.ready)document.fonts.ready.then(fit)})();
