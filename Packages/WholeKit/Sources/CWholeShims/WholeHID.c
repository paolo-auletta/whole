// The HID event system's temperature sensors. See CWholeShims.h.
//
// The usage page and usage, event type and field are used under the MIT License:
//
//   MIT License
//
//   Copyright (c) 2024 vladkens
//
//   Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
//   documentation files (the "Software"), to deal in the Software without restriction, including without limitation
//   the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and
//   to permit persons to whom the Software is furnished to do so, subject to the following conditions:
//
//   The above copyright notice and this permission notice shall be included in all copies or substantial portions of
//   the Software.
//
//   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
//   THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
//   CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
//   IN THE SOFTWARE.

#include "CWholeShims.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
#include <stdlib.h>

// Private IOKit functions (exported by IOKit.framework, not in the SDK headers).
typedef struct __IOHIDEvent *IOHIDEventRef;
extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options,
                                                 int64_t timestamp);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

enum {
    kHIDPage_AppleVendor = 0xff00,
    kHIDUsage_AppleVendor_TemperatureSensor = 0x0005,
    kIOHIDEventTypeTemperature = 15,
};

// IOHIDEventFieldBase(type): the first field of an event type.
#define WHOLE_HID_FIELD_BASE(type) ((type) << 16)

struct WholeHIDThermal {
    IOHIDEventSystemClientRef client;
    CFArrayRef services;
};

// Whether `service`'s integer property `key` equals `expected`.
static bool has_number(IOHIDServiceClientRef service, CFStringRef key, int expected) {
    CFTypeRef value = IOHIDServiceClientCopyProperty(service, key);
    if (value == NULL) return false;
    int number = 0;
    bool matches = CFGetTypeID(value) == CFNumberGetTypeID() &&
                   CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &number) && number == expected;
    CFRelease(value);
    return matches;
}

WholeHIDThermalRef whole_hid_thermal_open(void) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (client == NULL) return NULL;

    // The unfiltered snapshot, filtered here. With a matching dictionary that matches nothing, the event system
    // returns NULL rather than an empty array (macOS 27.2), which would look like a failure to reach it. NULL from
    // the unfiltered call is a real failure; an empty result after filtering is a completed match with no sensors
    // (CI VMs), returned as an empty handle so the caller stops retrying.
    CFArrayRef all = IOHIDEventSystemClientCopyServices(client);
    if (all == NULL) {
        CFRelease(client);
        return NULL;
    }
    CFMutableArrayRef services = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    if (services == NULL) {
        CFRelease(all);
        CFRelease(client);
        return NULL;
    }
    for (CFIndex index = 0; index < CFArrayGetCount(all); index++) {
        IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(all, index);
        if (has_number(service, CFSTR("PrimaryUsagePage"), kHIDPage_AppleVendor) &&
            has_number(service, CFSTR("PrimaryUsage"), kHIDUsage_AppleVendor_TemperatureSensor)) {
            CFArrayAppendValue(services, service);
        }
    }
    CFRelease(all);

    WholeHIDThermalRef thermal = malloc(sizeof(*thermal));
    if (thermal == NULL) {
        CFRelease(services);
        CFRelease(client);
        return NULL;
    }
    thermal->client = client;
    thermal->services = services;
    return thermal;
}

void whole_hid_thermal_close(WholeHIDThermalRef thermal) {
    if (thermal == NULL) return;
    CFRelease(thermal->services);
    CFRelease(thermal->client);
    free(thermal);
}

size_t whole_hid_thermal_count(WholeHIDThermalRef thermal) { return (size_t)CFArrayGetCount(thermal->services); }

static IOHIDServiceClientRef service_at(WholeHIDThermalRef thermal, size_t index) {
    if (index >= (size_t)CFArrayGetCount(thermal->services)) return NULL;
    return (IOHIDServiceClientRef)CFArrayGetValueAtIndex(thermal->services, (CFIndex)index);
}

bool whole_hid_thermal_name(WholeHIDThermalRef thermal, size_t index, char *name, size_t capacity) {
    IOHIDServiceClientRef service = service_at(thermal, index);
    if (service == NULL || capacity == 0) return false;
    CFTypeRef product = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
    if (product == NULL) return false;
    bool ok = CFGetTypeID(product) == CFStringGetTypeID() &&
              CFStringGetCString((CFStringRef)product, name, (CFIndex)capacity, kCFStringEncodingUTF8);
    CFRelease(product);
    return ok;
}

bool whole_hid_thermal_read(WholeHIDThermalRef thermal, size_t index, double *celsius) {
    IOHIDServiceClientRef service = service_at(thermal, index);
    if (service == NULL) return false;
    IOHIDEventRef event = IOHIDServiceClientCopyEvent(service, kIOHIDEventTypeTemperature, 0, 0);
    if (event == NULL) return false;
    *celsius = IOHIDEventGetFloatValue(event, WHOLE_HID_FIELD_BASE(kIOHIDEventTypeTemperature));
    CFRelease(event);
    return true;
}
