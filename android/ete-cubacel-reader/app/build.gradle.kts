plugins {
    id("com.android.application")
}

android {
    namespace = "cu.tiendaelcastillo.etecsa"
    compileSdk = 36

    defaultConfig {
        applicationId = "cu.tiendaelcastillo.etecsa"
        minSdk = 26
        targetSdk = 35
        versionCode = 5
        versionName = "0.4.0"

        buildConfigField("String", "CUBACEL_SUPABASE_URL", "\"https://kmotmgpzmeooznyymcxl.supabase.co\"")
        buildConfigField("String", "CUBACEL_SUPABASE_ANON_KEY", "\"sb_publishable_HoBvYGVzKvsY29k9bSs6wQ_wFCgAHJC\"")
    }

    buildFeatures {
        buildConfig = true
    }
}

dependencies {
    implementation("androidx.work:work-runtime-ktx:2.12.0")
    testImplementation("junit:junit:4.13.2")
}
