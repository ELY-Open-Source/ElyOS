# Calls elyd through the Python SDK as the sdk VM test's application: a memory added and found, an intent made current and read back through Intents.Current, and a chat turn to its Done or Failed; prints the results as JSON.
import json

from ely_sdk import Chat, Intents, Memory
from jeepney import HeaderFields, MatchRule, Properties
from jeepney.io.blocking import open_dbus_connection
from jeepney.wrappers import unwrap_msg

connection = open_dbus_connection(bus="SYSTEM")


def call(message):
    return unwrap_msg(connection.send_and_get_reply(message))


memory = call(Memory().Add("work", "fact", "the python report is due on Friday"))[0]
hits = call(Memory().Search("python", [], 10))[0]
intent = call(Intents().Add("write the python report", "", 0, 0))[0]
call(Intents().SetStatus(intent, "doing"))
current = call(Properties(Intents()).get("Current"))[0][1]
with connection.filter(MatchRule(type="signal", interface="org.elyos.Ely.Chat")) as signals:
    request = call(Chat().Start("python", "hello", {}))[0]
    while True:
        signal = connection.recv_until_filtered(signals)
        if signal.header.fields[HeaderFields.member] in ("Done", "Failed") and signal.body[0] == request:
            ended = [signal.header.fields[HeaderFields.member], signal.body[1]]
            break
print(json.dumps({"memory": memory, "hits": [[hit[0], hit[3]] for hit in hits], "intent": intent, "current": current, "ended": ended}))
