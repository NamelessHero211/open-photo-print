"""Read pending CUPS jobs and printer-reported IPP supplies."""
from http.client import HTTPConnection, HTTPSConnection, HTTPException
from ipaddress import ip_address
import re
import struct
from urllib.parse import quote, urlsplit, urlunsplit

from services import command

ATTRIBUTES = ("marker-names", "marker-levels", "marker-types",
              "printer-supply", "printer-supply-description")


def pending_jobs(printer):
    if not printer:
        return []
    jobs = []
    for line in command("lpstat", "-W", "not-completed", "-o", printer).splitlines():
        data = line.split(maxsplit=3)
        if len(data) == 4 and data[0].startswith(printer + "-"):
            jobs.append(tuple(data))
    return jobs


def printer_address(value):
    """Turn a bare IP address or hostname into a direct IPP endpoint."""
    value = value.strip()
    if not value:
        return ""
    if "://" not in value:
        host = value.removeprefix("[").removesuffix("]")
        try:
            address = ip_address(host)
            value = f"ipp://[{host}]/ipp/print" if address.version == 6 else f"ipp://{host}/ipp/print"
        except ValueError:
            if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{0,252}", value):
                raise ValueError("Enter a printer IP address, hostname, or ipp:// URL.")
            value = "ipp://" + value + "/ipp/print"
    uri = urlsplit(value)
    if (uri.scheme not in ("ipp", "ipps") or not uri.hostname or uri.username or uri.password
            or uri.query or uri.fragment or not 0 < (uri.port or 631) < 65536
            or any(character.isspace() for character in value)):
        raise ValueError("Enter a valid ipp:// or ipps:// printer address without credentials.")
    return urlunsplit((uri.scheme, uri.netloc, uri.path or "/ipp/print", "", ""))


def destination_endpoint(printer):
    for line in command("lpstat", "-v", printer).splitlines():
        prefix = f"device for {printer}: "
        if not line.startswith(prefix):
            continue
        uri = urlsplit(line[len(prefix):].strip())
        if uri.scheme in ("ipp", "ipps"):
            return printer_address(uri.geturl())
        if uri.scheme in ("socket", "lpd") and uri.hostname:
            return printer_address(uri.hostname)
    return ""


def request_bytes(url):
    def field(tag, name, value):
        key, data = name.encode("ascii"), value.encode("utf-8")
        return bytes([tag]) + struct.pack(">H", len(key)) + key + struct.pack(">H", len(data)) + data

    result = bytearray(struct.pack(">BBHI", 1, 1, 0x0B, 1) + b"\x01")
    result.extend(field(0x47, "attributes-charset", "utf-8"))
    result.extend(field(0x48, "attributes-natural-language", "en"))
    result.extend(field(0x45, "printer-uri", url))
    for index, attribute in enumerate(ATTRIBUTES):
        result.extend(field(0x44, "requested-attributes" if index == 0 else "", attribute))
    result.append(3)
    return bytes(result)


def read_attributes(body):
    if len(body) < 9:
        raise ValueError("Incomplete IPP response.")
    _, _, status, request_id = struct.unpack_from(">BBHI", body)
    if status > 0x00FF or request_id != 1:
        raise ValueError("The printer did not return supply information.")
    offset, group, name = 8, 0, ""
    result = {}

    def take_field():
        nonlocal offset
        length = struct.unpack_from(">H", body, offset)[0]
        offset += 2
        end = offset + length
        if end > len(body):
            raise ValueError("Truncated IPP field.")
        data, offset = body[offset:end], end
        return data

    try:
        while offset < len(body):
            tag = body[offset]
            offset += 1
            if tag == 3:
                return result
            if tag < 0x10:
                group, name = tag, ""
                continue
            key, data = take_field(), take_field()
            if key:
                name = key.decode("ascii", errors="replace")
            if group == 4 and name in ATTRIBUTES:
                if tag == 0x21 and len(data) == 4:
                    value = struct.unpack(">i", data)[0]
                elif tag == 0x30 or tag >= 0x40:
                    value = data.decode("utf-8", errors="replace")
                else:
                    value = None
                result.setdefault(name, []).append(value)
    except struct.error as error:
        raise ValueError("Truncated IPP response.") from error
    raise ValueError("Incomplete IPP response.")


def supply_levels(attributes):
    names = attributes.get("marker-names", [])
    types = attributes.get("marker-types", [])
    allowed = {"ink", "inkcartridge", "toner", "tonercartridge", "other", "unknown"}
    levels = [
        (str(names[i] or f"Supply {i + 1}") if i < len(names) else f"Supply {i + 1}", level)
        for i, level in enumerate(attributes.get("marker-levels", []))
        if isinstance(level, int) and 0 <= level <= 100
        and (i >= len(types) or not types[i] or str(types[i]).lower().replace("-", "") in allowed)
    ]
    if levels:
        return levels

    descriptions = attributes.get("printer-supply-description", [])
    for i, supply in enumerate(attributes.get("printer-supply", [])):
        parts = (item.strip().split("=", 1) for item in str(supply).split(";") if "=" in item)
        fields = {key.lower(): value for key, value in parts}
        if fields.get("class", "").lower() != "supplythatisconsumed" or fields.get("type", "").lower() not in allowed:
            continue
        try:
            capacity, remaining = int(fields["maxcapacity"]), int(fields["level"])
        except (KeyError, ValueError):
            continue
        if capacity > 0 and 0 <= remaining <= capacity:
            name = (descriptions[i] or f"Supply {i + 1}") if i < len(descriptions) else f"Supply {i + 1}"
            levels.append((str(name), round(100 * remaining / capacity)))
    return levels


def read_ink(endpoint):
    uri = urlsplit(endpoint)
    connection = (HTTPSConnection if uri.scheme == "ipps" else HTTPConnection)(
        uri.hostname, uri.port or 631, timeout=3)
    try:
        connection.request("POST", uri.path or "/ipp/print", request_bytes(endpoint),
                           {"Content-Type": "application/ipp", "Accept": "application/ipp"})
        response = connection.getresponse()
        if response.status != 200 or "application/ipp" not in response.getheader("Content-Type", "").lower():
            raise ValueError("The printer did not answer the IPP supply query.")
        data = response.read(65537)
        if len(data) > 65536:
            raise ValueError("The IPP supply response was too large.")
        return supply_levels(read_attributes(data))
    finally:
        connection.close()


def refresh_ink(printer, configured=""):
    if not printer:
        return [], ""
    endpoint = configured
    if not endpoint:
        try:
            endpoint = destination_endpoint(printer)
        except (RuntimeError, ValueError):
            endpoint = ""
    if endpoint:
        try:
            levels = read_ink(endpoint)
            if levels:
                return levels, "From printer"
        except (OSError, ValueError, HTTPException):
            pass
    # CUPS may have cached supplies even when a queue hides the device address.
    try:
        levels = read_ink(f"ipp://localhost:631/printers/{quote(printer, safe='')}")
        if levels:
            return levels, "Reported by CUPS"
    except (OSError, ValueError, HTTPException):
        pass
    return [], "Levels unavailable"
