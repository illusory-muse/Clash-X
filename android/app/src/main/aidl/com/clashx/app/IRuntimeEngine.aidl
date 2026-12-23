package com.clashx.app;

import android.os.ParcelFileDescriptor;

// Only the VPN supervisor binds this private process. The descriptor received
// here is a duplicate, not the lifetime owner of Android's VPN network.
interface IRuntimeEngine {
    // Verified mixed port, or zero on failure.
    int start(String configPath, in @nullable ParcelFileDescriptor tun,
              String controller, String secret);
    // null = applied, "rejected" = old runtime intact, "unconfirmed" = invalidate.
    @nullable String reload(String configPath);
    void stop();
    void networkChanged();
}
