/*
 * Replaces the stock anonymous restore filter of DeviceManager.readAndInitDevicesFromStorage
 * (stock: keep every saved smartphone whose type is not UNKNOWN). Same class name and
 * constructor, so the stock DeviceManager links to it unchanged; it also drops the stale
 * wireless Android Auto / CarLife entries the MMI offers no way to delete
 * (com.luka.carplay.connectivity.SavedPhoneListCleanup). Only used while restoring the saved
 * list at HMI start.
 *
 * Java 1.4 source. Never throws into the HMI.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
package de.audi.app.terminalmode.device;

import com.luka.carplay.connectivity.SavedPhoneListCleanup;

import de.audi.app.terminalmode.SmartphoneManager;
import de.audi.atip.utils.collections.Predicate;

class DeviceManager$2 implements Predicate {
    private final DeviceManager owner;

    DeviceManager$2(DeviceManager owner) {
        this.owner = owner;
    }

    public boolean apply(TMDevice device) {
        if (device == null) return false;
        SmartphoneManager.SmartphoneType type = device.smartphoneType();
        if (type == null || !type.isNot(SmartphoneManager.SmartphoneType.UNKNOWN)) return false;
        try {
            return SavedPhoneListCleanup.keep(type.name(), device.getDevicename());
        } catch (Throwable e) {
            return true;
        }
    }

    public boolean apply(Object device) {
        return device instanceof TMDevice && apply((TMDevice) device);
    }
}
