plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
android {
    namespace = "dev.androidsidecar.viewer"
    compileSdk = 34
    defaultConfig {
        applicationId = "dev.androidsidecar.viewer"
        minSdk = 26
        targetSdk = 34
        versionCode = 10
        versionName = "0.10"
    }
    kotlinOptions { jvmTarget = "17" }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
