const {RE2JS} = require('re2js');
function values(input) {
  if(input===null || input===undefined) return '';
  if(typeof input!=='object') return String(input);
  return Object.values(input).map(values).join('\n');
}
function snapshot(rows,previous) {
  const prior=new Map(previous.map(row=>[row.id,row]));
  return Object.freeze(rows.map(row=>{
    const old=prior.get(row.id);
    return {...row,speed:{upload:old?row.upload-old.upload:0,download:old?row.download-old.download:0},startTime:Date.parse(row.start)};
  }));
}
function sorted(rows,order,reverse) {
  let result;
  if (order === 5) {
    result = rows.slice().sort((a,b) =>
      String(b.metadata?.host || b.metadata?.destinationIP || '').localeCompare(
        String(a.metadata?.host || a.metadata?.destinationIP || '')
      )
    );
  } else {
    const score=[r=>r.speed.upload,r=>r.speed.download,r=>r.upload,r=>r.download,r=>-r.startTime][order] || (r=>-r.startTime);
    result=rows.slice().sort((a,b)=>score(b)-score(a));
  }
  return reverse?result.reverse():result;
}
const searchCache=new WeakMap();
function filter(rows,query) {
  if(!query)return rows;
  const word=query.toLowerCase();
  let pattern;
  if(/[.*+?^$()[\]{}|\\]/.test(query)){
    try{pattern=RE2JS.compile(query,RE2JS.CASE_INSENSITIVE)}catch{}
  }
  return rows.filter(row=>{
    let entry=searchCache.get(row);
    if(!entry){
      const {startTime,...data}=row;
      const text=values(data);
      entry={text,lower:text.toLowerCase()};
      searchCache.set(row,entry);
    }
    return pattern?pattern.matcher(entry.text).find():entry.lower.includes(word);
  });
}
module.exports={snapshot,sorted,filter};
