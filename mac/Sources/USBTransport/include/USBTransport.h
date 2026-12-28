#ifndef ANDROID_SIDECAR_USB_TRANSPORT_H
#define ANDROID_SIDECAR_USB_TRANSPORT_H
#include <stdint.h>

typedef struct {
    uint64_t location;
    uint16_t vendor;
    uint16_t product;
    int accessory;
} ASCUSBDevice;

typedef struct ASCUSBHandle ASCUSBHandle;
int asc_usb_scan(ASCUSBDevice *devices, int capacity);
ASCUSBHandle *asc_usb_open(uint64_t location, int *error);
int asc_usb_read(ASCUSBHandle *handle, unsigned char *buffer, int size, int timeout_ms);
int asc_usb_write(ASCUSBHandle *handle, const unsigned char *buffer, int size, int timeout_ms);
void asc_usb_close(ASCUSBHandle *handle);
const char *asc_usb_error(int error);
#endif
