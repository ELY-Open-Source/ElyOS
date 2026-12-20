/**
 * elyd's interfaces on the system bus (docs/elyd.md section 3) as a dbus-next proxy object built from org.elyos.Ely.xml, without introspecting elyd.
 * `getInterface("org.elyos.Ely.Memory")` and the other interfaces of the file give each one's methods and signals; `org.freedesktop.DBus.Properties` reads `Intents.Current`.
 */
import { readFileSync } from "node:fs";
import dbus from "dbus-next";

export const SERVICE = "org.elyos.Ely";
export const PATH = "/org/elyos/Ely";
const XML = readFileSync(new URL("../org.elyos.Ely.xml", import.meta.url), "utf8");

export function connect(bus: dbus.MessageBus = dbus.systemBus()): Promise<dbus.ProxyObject> {
  return bus.getProxyObject(SERVICE, PATH, XML);
}
