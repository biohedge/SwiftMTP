"""Проверка чтения DBI на подключённой консоли при закрытом SwiftMTP Local."""
import ctypes
import json
from pathlib import Path
from queue import Queue
from tempfile import TemporaryDirectory
from uuid import uuid4


library = Path("/Applications/SwiftMTP Local.app/Contents/Frameworks/gomtp.dylib")
mtp = ctypes.CDLL(str(library))
responses = Queue()
callback = ctypes.CFUNCTYPE(None, ctypes.c_char_p)(responses.put)
ignore = ctypes.CFUNCTYPE(None, ctypes.c_char_p)(lambda _: None)
session = str(uuid4())


def request(name, **params):
    func = getattr(mtp, name)
    func.restype = None
    if params:
        payload = json.dumps(dict(params, sessionId=session, requestId=str(uuid4())))
        if name == "DownloadFiles":
            func(payload.encode(), ignore, ignore, callback)
        else:
            func(payload.encode(), callback)
    else:
        func(callback)
    result = json.loads(responses.get(timeout=15))
    if result.get("error") or result.get("complete") is False:
        raise RuntimeError(result.get("error") or "Неполный ответ")
    return result["data"]


device = next(d for d in request("FetchAvailableDevices")
              if d["model"] == "DBI" and (d["vendorId"], d["productId"]) == (1406, 8221))
device_id = "1406|8221|" + device["serialNumber"]
request("Initialize", deviceId=device_id, deviceTimeZone="UTC")
try:
    request("FetchStorages", deviceId=device_id)
    root = request("Walk", deviceId=device_id, storageId=65537, fullPath="/", walkSequence=1)
    print("Объектов в корне:", len(root))
    folder = next(item for item in root if item["isFolder"])
    nested = request("Walk", deviceId=device_id, storageId=65537,
                     fullPath="/" + folder["name"], walkSequence=2)
    print("Объектов во вложенной папке:", len(nested))
    # При подготовке скачивания библиотека повторно читает корень асинхронно.
    files = sorted((item for item in root if not item["isFolder"]
                    and 0 < item["size"] <= 1024 * 1024), key=lambda item: item["size"])[:2]
    if not files:
        raise RuntimeError("Для проверки нужен небольшой файл в корне DBI")
    with TemporaryDirectory() as destination:
        paths = {"/" + item["name"]: item for item in files}
        if any(Path(item["name"]).name != item["name"] for item in files):
            raise ValueError("Недопустимое имя файла")
        request("DownloadFiles", deviceId=device_id, storageId=65537,
                sources=list(paths), destination=destination, preprocessFiles=True,
                sourceObjectIds={p: item["objectId"] for p, item in paths.items()},
                sourceIsDirectory={p: False for p in paths})
        for item in files:
            if (Path(destination) / item["name"]).stat().st_size != item["size"]:
                raise RuntimeError("Размер скопированного файла не совпадает")
        print("Скопировано файлов с проверкой размера:", len(files))
finally:
    request("Dispose", deviceId=device_id)
