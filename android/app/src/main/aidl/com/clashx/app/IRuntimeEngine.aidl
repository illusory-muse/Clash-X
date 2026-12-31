package com.clashx.app;

import android.os.ParcelFileDescriptor;

// Only the VPN supervisor binds this private process. The descriptor received
// here is a duplicate, not the lifetime owner of Android's VPN network.
interface IRuntimeEngine {
    // Deadlines use elapsedRealtime() on both sides of the private binding.
    // Verified mixed port, -1 for configuration rejection, or zero for other failure.
    int start(String configPath, in @nullable ParcelFileDescriptor tun,
              String controller, String secret, long deadlineMs);
    // null = applied, "rejected" = old runtime intact, "unconfirmed" = invalidate.
    @nullable String reload(String configPath, long deadlineMs);
    void stop(long deadlineMs);
    void networkChanged(long deadlineMs);
}
