#include "USBTransport.h"
#include <libusb.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct ASCUSBHandle {
    libusb_context *context;
    libusb_device_handle *device;
    unsigned char in_pipe;
    unsigned char out_pipe;
    int interface_number;
};

static uint64_t location_of(libusb_device *device) {
    uint8_t ports[7];
    int count = libusb_get_port_numbers(device, ports, sizeof(ports));
    if (count <= 0) return 0;
    uint64_t location = (uint64_t)libusb_get_bus_number(device) << 56;
    for (int i = 0; i < count; i++) location |= (uint64_t)ports[i] << (48 - i * 8);
    return location;
}

static int accessory(const struct libusb_device_descriptor *d) {
    return d->idVendor == 0x18d1 && (d->idProduct == 0x2d00 || d->idProduct == 0x2d01);
}

// Limit negotiation to Android vendors. The user must select a device before
// any vendor requests are sent.
static int android_vendor(uint16_t vendor) {
    switch (vendor) {
        case 0x18d1: case 0x2a70: case 0x22d9: case 0x04e8:
        case 0x2717: case 0x0bb4: case 0x12d1: case 0x2d95:
        case 0x0e8d: return 1;
        default: return 0;
    }
}

int asc_usb_scan(ASCUSBDevice *devices, int capacity) {
    libusb_context *ctx = NULL;
    int rc = libusb_init(&ctx);
    if (rc < 0) return rc;
    libusb_device **list = NULL;
    ssize_t count = libusb_get_device_list(ctx, &list);
    int found = 0;
    if (count < 0) { libusb_exit(ctx); return (int)count; }
    for (ssize_t i = 0; i < count && found < capacity; i++) {
        struct libusb_device_descriptor d;
        if (libusb_get_device_descriptor(list[i], &d) < 0 || !android_vendor(d.idVendor) ||
            d.bDeviceClass == LIBUSB_CLASS_HUB) continue;
        uint64_t location = location_of(list[i]);
        if (!location) continue;
        devices[found++] = (ASCUSBDevice){location, d.idVendor, d.idProduct, accessory(&d)};
    }
    libusb_free_device_list(list, 1);
    libusb_exit(ctx);
    return found;
}

static libusb_device_handle *open_at(libusb_context *ctx, uint64_t location, int require_accessory, int *error) {
    libusb_device **list = NULL;
    ssize_t count = libusb_get_device_list(ctx, &list);
    libusb_device_handle *handle = NULL;
    *error = LIBUSB_ERROR_NO_DEVICE;
    for (ssize_t i = 0; i < count; i++) {
        struct libusb_device_descriptor d;
        if (location_of(list[i]) != location || libusb_get_device_descriptor(list[i], &d) < 0 ||
            !android_vendor(d.idVendor) || (require_accessory && !accessory(&d))) continue;
        *error = libusb_open(list[i], &handle);
        break;
    }
    if (list) libusb_free_device_list(list, 1);
    return handle;
}

static int enter_accessory(libusb_device_handle *device) {
    unsigned char version[2] = {0};
    int rc = libusb_control_transfer(device, 0xc0, 51, 0, 0, version, 2, 1000);
    if (rc != 2 || (version[0] == 0 && version[1] == 0)) return LIBUSB_ERROR_NOT_SUPPORTED;
    const char *strings[] = {"AndroidSideCar", "AndroidSideCar", "Mac extended display", "1", "", "AndroidSideCar"};
    for (int i = 0; i < 6; i++) {
        int length = (int)strlen(strings[i]) + 1;
        rc = libusb_control_transfer(device, 0x40, 52, 0, i, (unsigned char *)strings[i], length, 1000);
        if (rc != length) return rc < 0 ? rc : LIBUSB_ERROR_IO;
    }
    rc = libusb_control_transfer(device, 0x40, 53, 0, 0, NULL, 0, 1000);
    return rc < 0 && rc != LIBUSB_ERROR_NO_DEVICE ? rc : 0;
}

ASCUSBHandle *asc_usb_open(uint64_t location, int *error) {
    libusb_context *ctx = NULL;
    *error = libusb_init(&ctx);
    if (*error < 0) return NULL;
    libusb_device_handle *device = open_at(ctx, location, 0, error);
    if (!device) { libusb_exit(ctx); return NULL; }
    struct libusb_device_descriptor d;
    libusb_get_device_descriptor(libusb_get_device(device), &d);
    if (!accessory(&d)) {
        *error = enter_accessory(device);
        libusb_close(device);
        device = NULL;
        if (*error < 0) { libusb_exit(ctx); return NULL; }
        for (int i = 0; i < 48 && !device; i++) {
            usleep(250000);
            device = open_at(ctx, location, 1, error);
        }
        if (!device) { libusb_exit(ctx); return NULL; }
    }
    int configuration = 0;
    *error = libusb_get_configuration(device, &configuration);
    if (*error == 0 && configuration != 1) *error = libusb_set_configuration(device, 1);
    if (*error < 0) { libusb_close(device); libusb_exit(ctx); return NULL; }
    *error = libusb_claim_interface(device, 0);
    if (*error < 0) { libusb_close(device); libusb_exit(ctx); return NULL; }
    ASCUSBHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) {
        libusb_release_interface(device, 0); libusb_close(device); libusb_exit(ctx);
        *error = LIBUSB_ERROR_NO_MEM; return NULL;
    }
    handle->context = ctx; handle->device = device; handle->interface_number = 0;
    struct libusb_config_descriptor *config = NULL;
    *error = libusb_get_active_config_descriptor(libusb_get_device(device), &config);
    if (*error == 0) {
        for (int i = 0; i < config->bNumInterfaces; i++) {
            const struct libusb_interface *iface = &config->interface[i];
            for (int j = 0; j < iface->num_altsetting; j++) {
                const struct libusb_interface_descriptor *alt = &iface->altsetting[j];
                if (alt->bInterfaceNumber != 0 || alt->bAlternateSetting != 0) continue;
                for (int k = 0; k < alt->bNumEndpoints; k++) {
                    const struct libusb_endpoint_descriptor *ep = &alt->endpoint[k];
                    if ((ep->bmAttributes & LIBUSB_TRANSFER_TYPE_MASK) != LIBUSB_TRANSFER_TYPE_BULK) continue;
                    if (ep->bEndpointAddress & LIBUSB_ENDPOINT_IN) handle->in_pipe = ep->bEndpointAddress;
                    else handle->out_pipe = ep->bEndpointAddress;
                }
            }
        }
        libusb_free_config_descriptor(config);
    }
    if (!handle->in_pipe || !handle->out_pipe) {
        *error = LIBUSB_ERROR_NOT_FOUND; asc_usb_close(handle); return NULL;
    }
    *error = 0;
    return handle;
}

int asc_usb_read(ASCUSBHandle *handle, unsigned char *buffer, int size, int timeout_ms) {
    int transferred = 0;
    int rc = libusb_bulk_transfer(handle->device, handle->in_pipe, buffer, size, &transferred, timeout_ms);
    if (transferred > 0) return transferred;
    return rc == LIBUSB_ERROR_TIMEOUT ? 0 : rc;
}

int asc_usb_write(ASCUSBHandle *handle, const unsigned char *buffer, int size, int timeout_ms) {
    int transferred = 0;
    int rc = libusb_bulk_transfer(handle->device, handle->out_pipe, (unsigned char *)buffer, size, &transferred, timeout_ms);
    return rc < 0 ? rc : transferred;
}

void asc_usb_close(ASCUSBHandle *handle) {
    if (!handle) return;
    libusb_release_interface(handle->device, handle->interface_number);
    libusb_close(handle->device);
    libusb_exit(handle->context);
    free(handle);
}

const char *asc_usb_error(int error) { return libusb_error_name(error); }
