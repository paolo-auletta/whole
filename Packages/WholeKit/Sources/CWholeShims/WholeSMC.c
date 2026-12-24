// Read-only access to the AppleSMC user client. See CWholeShims.h.
//
// The request layout and the commands are used under the MIT License:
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

#include <IOKit/IOKitLib.h>
#include <string.h>

// The struct the AppleSMC user client takes and returns for every call. Its natural C layout is the ABI (80 bytes).
typedef struct {
    char major;
    char minor;
    char build;
    char reserved;
    uint16_t release;
} SMCVersion;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCPLimitData;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} SMCKeyInfo;

typedef struct {
    uint32_t key;
    SMCVersion vers;
    SMCPLimitData pLimitData;
    SMCKeyInfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[WHOLE_SMC_MAX_BYTES];
} SMCKeyData;

_Static_assert(sizeof(SMCKeyData) == 80, "SMCKeyData must match the AppleSMC user client layout");

// The user client's single struct method, and the commands passed in `data8`. There is deliberately no write command.
enum {
    kSMCHandleYPCEvent = 2,
    kSMCReadKey = 5,
    kSMCGetKeyFromIndex = 8,
    kSMCGetKeyInfo = 9,
};

static bool smc_call(WholeSMCConnection connection, const SMCKeyData *input, SMCKeyData *output) {
    if (connection == 0) return false;
    memset(output, 0, sizeof(*output));
    size_t outputSize = sizeof(*output);
    kern_return_t result =
        IOConnectCallStructMethod(connection, kSMCHandleYPCEvent, input, sizeof(*input), output, &outputSize);
    // A short reply would leave zeroed fields (including `result`) looking like a valid answer.
    return result == KERN_SUCCESS && outputSize == sizeof(*output) && output->result == 0;
}

WholeSMCConnection whole_smc_open(void) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator) != KERN_SUCCESS) {
        return 0;
    }
    // Apple Silicon publishes several AppleSMC services; the keys live on "AppleSMCKeysEndpoint". Otherwise take the
    // first match.
    io_service_t chosen = IO_OBJECT_NULL;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        io_name_t name = {0};
        bool isEndpoint = IORegistryEntryGetName(service, name) == KERN_SUCCESS &&
                          strcmp(name, "AppleSMCKeysEndpoint") == 0;
        if (chosen == IO_OBJECT_NULL || isEndpoint) {
            if (chosen != IO_OBJECT_NULL) IOObjectRelease(chosen);
            chosen = service;
            if (isEndpoint) break;
        } else {
            IOObjectRelease(service);
        }
    }
    IOObjectRelease(iterator);
    if (chosen == IO_OBJECT_NULL) return 0;

    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(chosen, mach_task_self(), 0, &connection);
    IOObjectRelease(chosen);
    return result == KERN_SUCCESS ? connection : 0;
}

void whole_smc_close(WholeSMCConnection connection) {
    if (connection != 0) IOServiceClose(connection);
}

bool whole_smc_key_at_index(WholeSMCConnection connection, uint32_t index, uint32_t *key) {
    SMCKeyData input = {0}, output;
    input.data8 = kSMCGetKeyFromIndex;
    input.data32 = index;
    if (!smc_call(connection, &input, &output)) return false;
    *key = output.key;
    return true;
}

bool whole_smc_key_info(WholeSMCConnection connection, uint32_t key, uint32_t *size, uint32_t *type) {
    SMCKeyData input = {0}, output;
    input.key = key;
    input.data8 = kSMCGetKeyInfo;
    if (!smc_call(connection, &input, &output)) return false;
    *size = output.keyInfo.dataSize;
    *type = output.keyInfo.dataType;
    return true;
}

bool whole_smc_read(WholeSMCConnection connection, uint32_t key, uint32_t size, uint8_t *bytes) {
    if (size > WHOLE_SMC_MAX_BYTES) return false;
    SMCKeyData input = {0}, output;
    input.key = key;
    input.keyInfo.dataSize = size;
    input.data8 = kSMCReadKey;
    if (!smc_call(connection, &input, &output)) return false;
    memcpy(bytes, output.bytes, size);
    return true;
}
