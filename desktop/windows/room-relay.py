"""Electron Linux relay. Export only the one-byte wake characteristic."""
from gi.repository import Gio, GLib
import sys
ROOT='/org/thoth/relay'
SVC_PATH=ROOT+'/svc'
ADV_PATH='/org/thoth/advert'
SVC='a0630100-01c4-4d1e-9b2f-0011778899aa'
WAKE='a0630106-01c4-4d1e-9b2f-0011778899aa'
XML = """<node>
  <interface name="org.freedesktop.DBus.ObjectManager">
    <method name="GetManagedObjects">
      <arg type="a{oa{sa{sv}}}" direction="out"/>
    </method>
  </interface>
</node>"""

conn = None
objs = {}  # path -> (interface, props dict)


def reg_obj(path, iface, props):
    objs[path] = (iface, props)
    xml = f"""<node><interface name="{iface}">
      {"".join(f'<property name="{k}" type="{v[0]}" access="read"/>'
               for k, v in props.items())}
      <method name="ReadValue"><arg type="a{{sv}}" direction="in"/>
        <arg type="ay" direction="out"/></method>
      <method name="WriteValue"><arg type="ay" direction="in"/>
        <arg type="a{{sv}}" direction="in"/></method>
      <method name="StartNotify"/><method name="StopNotify"/>
      <signal name="PropertiesChanged"/>
    </interface></node>"""
    info = Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0]
    conn.register_object(path, info, method_call, get_prop, None)
    return info


def method_call(_c, _s, path, iface, method, params, _inv):
    inv = _inv
    try:
        if path == ROOT and method == "GetManagedObjects":
            out = {}
            for p, (i, props) in objs.items():
                if p == ADV_PATH: continue
                out[p] = {i: {k: GLib.Variant(t, v)
                              for k, (t, v) in props.items()}}
            inv.return_value(GLib.Variant("(a{oa{sa{sv}}})", (out,)))
            return
        uuid = objs.get(path, (None, {}))[1].get("UUID", ("s", ""))[1]
        if method == "Release":
            inv.return_value(None)
        elif method == "WriteValue":
            data = bytes(params.get_child_value(0).unpack())
            write_char(uuid, data)
            inv.return_value(None)
        else:
            inv.return_value(None)
    except Exception as exc:
        inv.return_error_literal(Gio.dbus_error_quark(), 0, str(exc))


def get_prop(_c, _s, path, iface, prop):
    _iface, props = objs.get(path, (None, {}))
    t, v = props.get(prop, ("s", ""))
    return GLib.Variant(t, v)



def write_char(uuid,data):
    if uuid==WAKE and data==b'\x01':
        print('wake',flush=True)

def registered(bus,result,kind):
    try:
        bus.call_finish(result)
    except GLib.Error as exc:
        print(exc,file=sys.stderr)
        loop.quit()
        return
    if kind=='Application':
        register('Advertisement',ADV_PATH)
    else:
        print('ready',flush=True)

def register(kind,path):
    interface='GattManager1' if kind=='Application' else 'LEAdvertisingManager1'
    conn.call('org.bluez','/org/bluez/hci0','org.bluez.'+interface,'Register'+kind,
              GLib.Variant('(oa{sv})',(path,{})),None,0,10000,None,registered,kind)

if __name__=='__main__':
    loop=GLib.MainLoop()
    conn=Gio.bus_get_sync(Gio.BusType.SYSTEM,None)
    reg_obj(ROOT,'org.freedesktop.DBus.ObjectManager',{})
    reg_obj(SVC_PATH,'org.bluez.GattService1',{'UUID':('s',SVC),'Primary':('b',True)})
    reg_obj(SVC_PATH+'/wake','org.bluez.GattCharacteristic1',
            {'UUID':('s',WAKE),'Service':('o',SVC_PATH),'Flags':('as',['write'])})
    reg_obj(ADV_PATH,'org.bluez.LEAdvertisement1',{'Type':('s','peripheral'),
        'ManufacturerData':('a{qv}',{65535:GLib.Variant('ay',b'TC1')}),'ServiceUUIDs':('as',[SVC])})
    register('Application',ROOT)
    loop.run()
