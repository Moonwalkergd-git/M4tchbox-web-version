// 10 rooms on a 5x2 grid of 400px cells, joined by doorways.
const ROOMS = [ // name, floor, detail, obstacles [x,y,w,h] inside the cell
 ['Volcano','#3b1d22','#ff6b35',[[150,150,100,100]]],
 ['Viewing Lobby','#1d2b45','#8fd3ff',[[90,70,220,24]]],
 ['Library','#33261d','#b98a52',[[80,90,90,30],[230,90,90,30],[80,280,90,30],[230,280,90,30]]],
 ['Scrapyard','#2d2f2b','#a3a88f',[[80,80,60,45],[260,110,45,70],[110,270,75,40]]],
 ['Lounge','#38203a','#d58bc9',[[80,90,110,40],[250,270,70,50]]],
 ['Maze','#17302c','#4fbfa0',[[90,90,160,18],[292,90,18,160],[150,292,160,18],[90,150,18,160],[160,160,80,18]]],
 ['Dining Hall','#3a2a1c','#e8c07d',[[100,130,200,40],[100,240,200,40]]],
 ['Storage Room','#262633','#8a8fb8',[[60,60,70,70],[270,60,70,70],[270,270,70,70]]],
 ['Graveyard','#1b2a22','#9bb0a5',[[90,100,24,36],[190,100,24,36],[290,100,24,36],[140,260,24,36],[250,260,24,36]]],
 ['Atrium','#1f3240','#f2e8a0',[[170,170,60,60]]]];
const FLOOR=[], BLOCKS=[];
ROOMS.forEach((r,i)=>{const x=i%5*400, y=(i/5|0)*400;
  FLOOR.push([x+30,y+30,340,340]);
  if(i%5<4) FLOOR.push([x+350,y+165,100,70]);
  if(i<5) FLOOR.push([x+165,y+350,70,100]);
  r[3].forEach(o=>BLOCKS.push([x+o[0],y+o[1],o[2],o[3]]));
});
const inside=(x,y,[a,b,w,h])=>x>=a&&x<=a+w&&y>=b&&y<=b+h;
const walkable=(x,y)=>[[-8,-8],[8,-8],[-8,8],[8,8]].every(([i,j])=>
  FLOOR.some(f=>inside(x+i,y+j,f))&&!BLOCKS.some(b=>inside(x+i,y+j,b)));
const roomName=(x,y)=>ROOMS[Math.min(4,x/400|0)+(y<400?0:5)][0];
