#include <dlfcn.h>
#include <libusb.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

// В локальной сборке gomtp обращается к libusb через эту библиотеку.
// Просмотр папок использует синхронные запросы, копирование — асинхронные.
static pthread_once_t once = PTHREAD_ONCE_INIT;
static typeof(&libusb_bulk_transfer) transfer;
static typeof(&libusb_submit_transfer) submit;

static void loadTransfer(void) {
    void *usb = dlopen("@loader_path/libusb.dylib", RTLD_NOW | RTLD_FIRST);
    if (usb) {
        transfer = dlsym(usb, "libusb_bulk_transfer");
        submit = dlsym(usb, "libusb_submit_transfer");
    }
}

static uint32_t word(const unsigned char *p) {
    uint32_t value;
    memcpy(&value, p, sizeof(value));
    return value;
}

// Только ответ GetObjectInfo на соответствующую команду. Никогда не ищем
// заголовки внутри потока содержимого файла.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
struct Request {
    libusb_device_handle *handle;
    uint32_t transaction;
    libusb_transfer_cb_fn callback;
    void *userData;
    struct Request *next;
};
static struct Request *pending;

static struct Request *takeRequest(libusb_device_handle *handle) {
    pthread_mutex_lock(&lock);
    struct Request **link = &pending;
    while (*link && (*link)->handle != handle) link = &(*link)->next;
    struct Request *request = *link;
    if (request) *link = request->next;
    pthread_mutex_unlock(&lock);
    return request;
}

static void trackCommand(libusb_device_handle *handle, unsigned char *data, int length) {
    free(takeRequest(handle));
    if (length != 16 || word(data) != 16 || word(data+4) != 0x10080001) return;
    struct libusb_device_descriptor desc;
    if (libusb_get_device_descriptor(libusb_get_device(handle), &desc) ||
        desc.idVendor != 0x057e || desc.idProduct != 0x201d) return;
    struct Request *request = malloc(sizeof(*request));
    if (!request) return;
    request->handle = handle;
    request->transaction = word(data+8);
    pthread_mutex_lock(&lock);
    request->next = pending;
    pending = request;
    pthread_mutex_unlock(&lock);
}

static void normalizeParent(unsigned char *p, int size, uint32_t id) {
    // Заголовок MTP (12 байт), затем StorageID (+0) и ParentObject (+38).
    if (size < 64 || word(p) != (uint32_t)size || word(p+4) != 0x10080002 ||
        word(p+8) != id || !word(p+12) || word(p+12) != word(p+50)) return;
    memset(p+50, 0xff, 4);
}

int libusb_bulk_transfer(libusb_device_handle *handle, unsigned char ep,
                         unsigned char *data, int length, int *actual, unsigned int timeout) {
    pthread_once(&once, loadTransfer);
    if (!transfer) return LIBUSB_ERROR_OTHER;
    int rc = transfer(handle, ep, data, length, actual, timeout);
    if (ep & LIBUSB_ENDPOINT_IN) {
        struct Request *request = takeRequest(handle);
        if (request && !rc && actual) normalizeParent(data, *actual, request->transaction);
        free(request);
    } else {
        trackCommand(handle, data, !rc && actual ? *actual : 0);
    }
    return rc;
}

static void restoreCallback(struct libusb_transfer *t) {
    struct Request *request = t->user_data;
    t->callback = request->callback;
    t->user_data = request->userData;
    free(request);
}

static void objectInfoDone(struct libusb_transfer *t) {
    struct Request *request = t->user_data;
    if (t->status == LIBUSB_TRANSFER_COMPLETED)
        normalizeParent(t->buffer, t->actual_length, request->transaction);
    restoreCallback(t);
    if (t->callback) t->callback(t);
}

int libusb_submit_transfer(struct libusb_transfer *t) {
    pthread_once(&once, loadTransfer);
    if (!submit) return LIBUSB_ERROR_OTHER;
    if (t->type != LIBUSB_TRANSFER_TYPE_BULK) return submit(t);
    libusb_device_handle *handle = t->dev_handle;
    if (!(t->endpoint & LIBUSB_ENDPOINT_IN)) {
        trackCommand(handle, t->buffer, t->length);
        int rc = submit(t);
        if (rc) free(takeRequest(handle));
        return rc;
    }
    struct Request *request = takeRequest(handle);
    if (!request) return submit(t);
    request->callback = t->callback;
    request->userData = t->user_data;
    t->callback = objectInfoDone;
    t->user_data = request;
    int rc = submit(t);
    if (rc) restoreCallback(t);
    return rc;
}
