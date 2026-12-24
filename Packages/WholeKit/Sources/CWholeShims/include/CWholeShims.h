// C shims for system interfaces Swift can't call directly. See docs/STACK.md ("Metrics APIs"). The disk scanner's
// shim is in WholeScan.h.
//
// Temperatures: read-only access to the AppleSMC user client and to the HID event system's temperature sensors.
// Portions are under the MIT License; see the notices in WholeSMC.c and WholeHID.c.
// Nothing here writes an SMC key.
//
// None of these functions are thread-safe. Each handle must be confined to one serial queue by its Swift owner.

#ifndef CWHOLESHIMS_H
#define CWHOLESHIMS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "WholeScan.h"

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

// MARK: - SMC

/// The most bytes an SMC value can have.
#define WHOLE_SMC_MAX_BYTES 32

/// An open connection to the AppleSMC user client (an `io_connect_t`). 0 is never a valid connection.
typedef uint32_t WholeSMCConnection;

/// Opens the AppleSMC user client. Returns 0 when there is no SMC (CI VMs) or it can't be opened.
WholeSMCConnection whole_smc_open(void);

/// Closes a connection from `whole_smc_open`. Does nothing for 0.
void whole_smc_close(WholeSMCConnection connection);

/// The key at `index`, as a big-endian four-character code (`'Tp01'`). False when the call fails.
bool whole_smc_key_at_index(WholeSMCConnection connection, uint32_t index, uint32_t *key);

/// The size in bytes and the type (a four-character code such as `'flt '`) of `key`. False when the key doesn't exist.
bool whole_smc_key_info(WholeSMCConnection connection, uint32_t key, uint32_t *size, uint32_t *type);

/// Reads `size` bytes of `key` into `bytes`, which must hold `WHOLE_SMC_MAX_BYTES`. False when the read fails or
/// `size` is larger than `WHOLE_SMC_MAX_BYTES`.
bool whole_smc_read(WholeSMCConnection connection, uint32_t key, uint32_t size, uint8_t *bytes);

// MARK: - HID event system

/// The HID event system's temperature sensors, matched once when opened.
typedef struct WholeHIDThermal *WholeHIDThermalRef;

/// Matches the temperature sensors. Returns NULL when the event system can't be reached; a handle with a count of 0
/// when it has no temperature sensors (CI VMs).
WholeHIDThermalRef _Nullable whole_hid_thermal_open(void);

/// Releases a handle from `whole_hid_thermal_open`. Does nothing for NULL.
void whole_hid_thermal_close(WholeHIDThermalRef _Nullable thermal);

/// The number of sensors matched when the handle was opened.
size_t whole_hid_thermal_count(WholeHIDThermalRef thermal);

/// Copies the product name of sensor `index` (UTF-8, NUL-terminated). False when it has none or it doesn't fit in
/// `capacity` bytes.
bool whole_hid_thermal_name(WholeHIDThermalRef thermal, size_t index, char *name, size_t capacity);

/// The current temperature of sensor `index` in degrees Celsius. False when the sensor has no reading.
bool whole_hid_thermal_read(WholeHIDThermalRef thermal, size_t index, double *celsius);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif  // CWHOLESHIMS_H
