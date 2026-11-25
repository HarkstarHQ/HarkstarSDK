plugins {
    id("com.android.kotlin.multiplatform.library") version "9.5.1" apply false
    id("com.android.application") version "9.5.1" apply false
    id("com.android.library") version "9.5.1" apply false
    kotlin("multiplatform") version "2.4.21" apply false
    kotlin("plugin.serialization") version "2.4.21" apply false
    // The sample's Firebase settings, from its google-services.json when one is there.
    id("com.google.gms.google-services") version "4.4.4" apply false
}
