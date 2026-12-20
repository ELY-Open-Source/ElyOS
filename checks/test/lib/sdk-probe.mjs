// Calls elyd through the TypeScript SDK, whose dist/index.js is the first argument, as the sdk VM test's application: the Python probe's calls, printed as JSON.
const { connect } = await import(process.argv[2]);
const ely = await connect();
const memory = ely.getInterface("org.elyos.Ely.Memory");
const intents = ely.getInterface("org.elyos.Ely.Intents");
const chat = ely.getInterface("org.elyos.Ely.Chat");

const added = await memory.Add("work", "fact", "the node report is due on Monday");
const hits = await memory.Search("node", [], 10);
const intent = await intents.Add("write the node report", "", 0n, 0n);
await intents.SetStatus(intent, "doing");
const current = await ely.getInterface("org.freedesktop.DBus.Properties").Get("org.elyos.Ely.Intents", "Current");
const ended = new Map();
let wake = () => {};
for (const member of ["Done", "Failed"]) {
  chat.on(member, (request, detail) => {
    ended.set(request, [member, detail]);
    wake();
  });
}
const request = await chat.Start("node", "hello", {});
while (!ended.has(request)) {
  await new Promise((resolve) => {
    wake = resolve;
  });
}
const result = { memory: added, hits: hits.map((hit) => [hit[0], hit[3]]), intent, current: current.value, ended: ended.get(request) };
console.log(JSON.stringify(result, (_, value) => (typeof value === "bigint" ? Number(value) : value)));
ely.bus.disconnect();
