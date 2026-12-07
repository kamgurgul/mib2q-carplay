/*
 * QNX 6.5 <sys/usbdi.h> compatibility header for aa_wireless.c and host unit tests.
 * On QNX 6.5 (__QNXNTO__) this pulls in the real system header verbatim; on host Linux
 * it mirrors the exact struct layouts and constants from QNX 6.5 sys/usbdi.h / sys/usb100.h.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef AA_USBDI_COMPAT_H
#define AA_USBDI_COMPAT_H

#ifdef __QNXNTO__
#include <errno.h>
#include <sys/usbdi.h>
#else
#include <errno.h>
#include <stddef.h>
#include <stdint.h>

#ifndef EOK
#define EOK 0
#endif

#define USBD_VERSION          0x0101
#define USBD_CONNECT_WAIT     60
#define USBD_CONNECT_WILDCARD 0xffffffffu

#define URB_DIR_IN        0x00000001u
#define URB_DIR_OUT       0x00000002u
#define URB_DIR_NONE      0x00000003u
#define URB_SHORT_XFER_OK 0x00000004u

#define USBD_URB_STATUS_MASK     0xFF000000u
#define USBD_STATUS_INPROG       0x00000000u
#define USBD_STATUS_CMP          0x01000000u
#define USBD_STATUS_CMP_ERR      0x02000000u
#define USBD_STATUS_TIMEOUT      0x04000000u
#define USBD_STATUS_ABORTED      0x08000000u
#define USBD_STATUS_DEV_NOANSWER 0x00000005u

#define USBD_TIME_DEFAULT  0x00000000u
#define USBD_TIME_INFINITY 0xFFFFFFFFu

#define USB_DESC_DEVICE        0x01
#define USB_DESC_CONFIGURATION 0x02
#define USB_DESC_STRING        0x03
#define USB_DESC_INTERFACE     0x04
#define USB_DESC_ENDPOINT      0x05

#define USB_ENDPOINT_MASK  0x0F
#define USB_ENDPOINT_IN    0x80
#define USB_ENDPOINT_OUT   0x00
#define USB_ATTRIB_CONTROL 0x00
#define USB_ATTRIB_BULK    0x02

struct usbd_connection;
struct usbd_desc_node;
struct usbd_device;
struct usbd_pipe;
struct usbd_urb;

typedef struct _usb100_generic_descriptor {
    uint8_t bLength;
    uint8_t bDescriptorType;
    uint8_t bGeneric[1];
} usb100_generic_descriptor_t;

typedef struct usbd_device_descriptor {
    uint8_t bLength;
    uint8_t bDescriptorType;
    uint16_t bcdUSB;
    uint8_t bDeviceClass;
    uint8_t bDeviceSubClass;
    uint8_t bDeviceProtocol;
    uint8_t bMaxPacketSize0;
    uint16_t idVendor;
    uint16_t idProduct;
    uint16_t bcdDevice;
    uint8_t iManufacturer;
    uint8_t iProduct;
    uint8_t iSerialNumber;
    uint8_t bNumConfigurations;
} usbd_device_descriptor_t;

typedef struct usbd_configuration_descriptor {
    uint8_t bLength;
    uint8_t bDescriptorType;
    uint16_t wTotalLength;
    uint8_t bNumInterfaces;
    uint8_t bConfigurationValue;
    uint8_t iConfiguration;
    uint8_t bmAttributes;
    uint8_t MaxPower;
} usbd_configuration_descriptor_t;

typedef struct usbd_string_descriptor {
    uint8_t bLength;
    uint8_t bDescriptorType;
    uint16_t bString[1];
} usbd_string_descriptor_t;

typedef struct usbd_interface_descriptor {
    uint8_t bLength;
    uint8_t bDescriptorType;
    uint8_t bInterfaceNumber;
    uint8_t bAlternateSetting;
    uint8_t bNumEndpoints;
    uint8_t bInterfaceClass;
    uint8_t bInterfaceSubClass;
    uint8_t bInterfaceProtocol;
    uint8_t iInterface;
} usbd_interface_descriptor_t;

typedef struct usbd_endpoint_descriptor {
    uint8_t bLength;
    uint8_t bDescriptorType;
    uint8_t bEndpointAddress;
    uint8_t bmAttributes;
    uint16_t wMaxPacketSize;
    uint8_t bInterval;
} usbd_endpoint_descriptor_t;

typedef union usbd_descriptors {
    usb100_generic_descriptor_t generic;
    usbd_device_descriptor_t device;
    usbd_configuration_descriptor_t configuration;
    usbd_string_descriptor_t string;
    usbd_interface_descriptor_t interface;
    usbd_endpoint_descriptor_t endpoint;
} usbd_descriptors_t;

typedef struct usbd_device_ident {
    uint32_t vendor;
    uint32_t device;
    uint32_t dclass;
    uint32_t subclass;
    uint32_t protocol;
} usbd_device_ident_t;

typedef struct usbd_device_instance {
    uint8_t path;
    uint8_t devno;
    uint16_t generation;
    usbd_device_ident_t ident;
    uint32_t config;
    uint32_t iface;
    uint32_t alternate;
} usbd_device_instance_t;

typedef struct usbd_funcs {
    uint32_t nentries;
    void (*insertion)(struct usbd_connection *, usbd_device_instance_t *instance);
    void (*removal)(struct usbd_connection *, usbd_device_instance_t *instance);
    void (*event)(struct usbd_connection *, usbd_device_instance_t *instance, uint16_t type);
} usbd_funcs_t;

typedef struct usbd_port_attachment {
    uint8_t upstream_devno;
    uint8_t upstream_port;
    uint8_t upstream_port_speed;
    uint8_t upstream_hc;
    uint8_t _reserved[4];
} usbd_port_attachment_t;

typedef struct usbd_bus_topology {
    usbd_port_attachment_t ports[64];
} usbd_bus_topology_t;

typedef struct usbd_connect_parm {
    const char *path;
    uint16_t vusb;
    uint16_t vusbd;
    uint32_t flags;
    int32_t argc;
    char **argv;
    uint32_t evtbufsz;
    usbd_device_ident_t *ident;
    usbd_funcs_t *funcs;
    uint16_t connect_wait;
    uint8_t evtprio;
    uint8_t _reserved[13];
} usbd_connect_parm_t;

extern int usbd_connect(usbd_connect_parm_t *parm, struct usbd_connection **connection);
extern int usbd_disconnect(struct usbd_connection *connection);
extern int usbd_topology_ext(struct usbd_connection *connection, uint8_t busno, usbd_bus_topology_t *tp);
extern int usbd_attach(struct usbd_connection *connection, usbd_device_instance_t *instance, size_t extra,
                       struct usbd_device **device);
extern int usbd_detach(struct usbd_device *device);
extern usbd_descriptors_t *usbd_parse_descriptors(struct usbd_device *device, struct usbd_desc_node *root, uint8_t type,
                                                  int index, struct usbd_desc_node **node);
extern char *usbd_string(struct usbd_device *device, uint8_t index, int langid);
extern int usbd_open_pipe(struct usbd_device *device, usbd_descriptors_t *desc, struct usbd_pipe **pipe);
extern int usbd_close_pipe(struct usbd_pipe *pipe);
extern int usbd_abort_pipe(struct usbd_pipe *pipe);
extern int usbd_reset_pipe(struct usbd_pipe *pipe);
extern void *usbd_alloc(size_t size);
extern void usbd_free(void *ptr);
extern struct usbd_urb *usbd_alloc_urb(struct usbd_urb *link);
extern struct usbd_urb *usbd_free_urb(struct usbd_urb *urb);
extern int usbd_setup_bulk(struct usbd_urb *urb, uint32_t flags, void *addr, uint32_t len);
extern int usbd_setup_vendor(struct usbd_urb *urb, uint32_t flags, uint16_t request, uint16_t rtype, uint16_t value,
                             uint16_t index, void *addr, uint32_t len);
extern int usbd_io(struct usbd_urb *urb, struct usbd_pipe *pipe,
                   void (*func)(struct usbd_urb *, struct usbd_pipe *, void *), void *handle, uint32_t timeout);
extern int usbd_urb_status(struct usbd_urb *urb, uint32_t *status, uint32_t *length);
#endif

#endif
