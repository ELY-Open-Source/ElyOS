# One chat turn over the system bus and, once it is done, the feedback argv[3] on the same connection: prints the request ID, the end signal and the feedback's result as JSON lines.
{ pkgs }:
pkgs.writers.writePython3Bin "ely-test-turn"
  {
    libraries = [ pkgs.python3Packages.jeepney ];
    flakeIgnore = [ "E501" ];
  }
  ''
    import json
    import sys

    from jeepney import DBusAddress, HeaderFields, MatchRule, MessageType, new_method_call
    from jeepney.io.blocking import open_dbus_connection

    session, text, feedback = sys.argv[1], sys.argv[2], sys.argv[3]
    chat = DBusAddress("/org/elyos/Ely", bus_name="org.elyos.Ely", interface="org.elyos.Ely.Chat")
    connection = open_dbus_connection(bus="SYSTEM")
    with connection.filter(MatchRule(type="signal", interface="org.elyos.Ely.Chat")) as signals:
        reply = connection.send_and_get_reply(new_method_call(chat, "Start", "ssa{sv}", (session, text, {})))
        assert reply.header.message_type == MessageType.method_return, reply.body
        request = reply.body[0]
        print(json.dumps({"request": request}), flush=True)
        while True:
            signal = connection.recv_until_filtered(signals)
            name = signal.header.fields[HeaderFields.member]
            if signal.body[0] == request and name in ("Done", "Failed"):
                print(json.dumps({"end": name}), flush=True)
                break
        answer = connection.send_and_get_reply(new_method_call(chat, "Feedback", "ss", (request, feedback)))
        if answer.header.message_type == MessageType.error:
            print(json.dumps({"feedback": answer.header.fields[HeaderFields.error_name]}), flush=True)
        else:
            print(json.dumps({"feedback": "ok"}), flush=True)
  ''
