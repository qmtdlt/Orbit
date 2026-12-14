// One scene per visual behavior. Standalone SVGs and the offline gallery use the same timing.
export const groups=['工作中','连接与等待','本轮结果','历史记录','已确认的动作']
export const catalog=[
 ['parallel','并行执行','正在执行 3 项操作',0,5,1.2],
 ['compact','压缩上下文','正在压缩上下文…',0,5,1.61],
 ['fetch','获取网页','正在获取网页内容',0,5,2.80],
 ['working','通用处理','正在处理…',0,5,1.68],
 ['reply','回复','正在回复…',0,5,1.75,'桌面端'],
 ['send','投递','正在投递…',1,5,1.98],
 ['sync','同步状态','正在同步状态…',1,5,1.65],
 ['reconnect','重新连接','正在重新连接…',1,5,1.58],
 ['waitHost','等电脑回复','等待电脑回复…',1,5,2.2,'兼容旧版主机'],
 ['pending','等待执行','等待执行',1,5,1.24],
 ['approval','等待批准','等待批准',1,5,1.4,'桌面端'],
 ['paused','已暂停','已暂停',1,1,1],
 ['stopping','正在停止','正在停止…',1,5,.69],
 ['done','已完成','已完成 · 用时 32 秒',2,1.4,1.38],
 ['failed','执行失败','执行失败 · 用时 6 秒',2,1.4,1.4],
 ['stopped','已停止','已停止 · 用时 9 秒',2,1,1],
 ['ended','本轮已结束','本轮已结束',2,1.2,1.2,'未收到具体结果'],
 ['cancelled','已取消','已取消',2,1.2,1.2,'单项操作'],
 ['record','执行记录','执行记录 · 3 项',3,1.2,1.2],
 ['thoughts','思考过程','思考过程',3,1.2,1.2],
 ['thinking','思考','正在思考…',4,6,2.2],
 ['tools','执行命令与工具','正在运行命令',4,6,.68],
 ['search','搜索','正在搜索…',4,6,2.36],
 ['reading','读取文件','正在读取文件…',4,5,1.54],
 ['editing','编辑文件','正在编辑文件…',4,5,2.84]
].map(([id,name,title,group,duration,still,note=''])=>({id,name,title,group,duration,still,note,loop:duration>=5}))
// Playback variants share the original icon's resting pose and poster slot.
export const variants=[
 {id:'recordActive',posterOf:'record',duration:3,loop:true}
]
export const accepted={
 thinking:['thinking/seated','thinking'],tools:['tools/bustle','bustle'],
 search:['search/profile','search'],reading:['reading','reading'],editing:['editing','editing']
}
