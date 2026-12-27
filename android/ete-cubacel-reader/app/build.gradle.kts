plugins {
    id("com.android.application")
}

val productionPublishableKey = providers.gradleProperty("cubacelProductionPublishableKey")
    .orElse(providers.environmentVariable("CUBACEL_PRODUCTION_PUBLISHABLE_KEY"))
    .orElse("sb_publishable_pDt0-wcwx7CBljuafRCwAw_j-GJYh3U")
    .get()

val releaseStorePath = providers.gradleProperty("androidReleaseStoreFile")
    .orElse(providers.environmentVariable("ANDROID_KEYSTORE_PATH"))
    .getOrElse("")
val releaseStorePassword = providers.gradleProperty("androidReleaseStorePassword")
    .orElse(providers.environmentVariable("ANDROID_KEYSTORE_PASSWORD"))
    .getOrElse("")
val releaseKeyAlias = providers.gradleProperty("androidReleaseKeyAlias")
    .orElse(providers.environmentVariable("ANDROID_KEY_ALIAS"))
    .getOrElse("")
val releaseKeyPassword = providers.gradleProperty("androidReleaseKeyPassword")
    .orElse(providers.environmentVariable("ANDROID_KEY_PASSWORD"))
    .getOrElse("")

val productionReleaseSigningConfigured = listOf(
    releaseStorePath,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword
).all { it.isNotBlank() }

fun buildConfigString(value: String): String {
    val escaped = value.replace("\\", "\\\\").replace("\"", "\\\"")
    return "\"$escaped\""
}

android {
    namespace = "cu.tiendaelcastillo.etecsa"
    compileSdk = 36

    defaultConfig {
        applicationId = "cu.tiendaelcastillo.etecsa"
        minSdk = 26
        targetSdk = 35
        versionCode = 6
        versionName = "0.5.0"
    }

    flavorDimensions += "environment"

    productFlavors {
        create("staging") {
            dimension = "environment"
            applicationIdSuffix = ".staging"
            versionNameSuffix = "-staging"
            manifestPlaceholders["appLabel"] = "Lector de pagos · Pruebas"
            manifestPlaceholders["listenerLabel"] = "Lector de pagos · Pruebas"
            buildConfigField(
                "String",
                "CUBACEL_SUPABASE_URL",
                buildConfigString("https://kmotmgpzmeooznyymcxl.supabase.co")
            )
            buildConfigField(
                "String",
                "CUBACEL_SUPABASE_ANON_KEY",
                buildConfigString("sb_publishable_HoBvYGVzKvsY29k9bSs6wQ_wFCgAHJC")
            )
        }

        create("production") {
            dimension = "environment"
            manifestPlaceholders["appLabel"] = "Lector de pagos"
            manifestPlaceholders["listenerLabel"] = "Lector de pagos"
            buildConfigField(
                "String",
                "CUBACEL_SUPABASE_URL",
                buildConfigString("https://kfllglkfncebpknnugnx.supabase.co")
            )
            buildConfigField(
                "String",
                "CUBACEL_SUPABASE_ANON_KEY",
                buildConfigString(productionPublishableKey)
            )
        }
    }

    if (productionReleaseSigningConfigured) {
        signingConfigs {
            create("productionRelease") {
                storeFile = file(releaseStorePath)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        getByName("release") {
            if (productionReleaseSigningConfigured) {
                signingConfig = signingConfigs.getByName("productionRelease")
            }
        }
    }

    buildFeatures {
        buildConfig = true
    }
}

tasks.configureEach {
    if (name.contains("Production", ignoreCase = true)) {
        doFirst {
            check(productionPublishableKey.startsWith("sb_publishable_")) {
                "Production build blocked: provide a valid Supabase publishable key."
            }
        }
    }

    if (name.contains("ProductionRelease", ignoreCase = true)) {
        doFirst {
            check(productionReleaseSigningConfigured) {
                "Production release blocked: configure the persistent Android keystore and signing values."
            }
        }
    }
}

dependencies {
    implementation("androidx.work:work-runtime-ktx:2.12.0")
    testImplementation("junit:junit:4.13.2")
}
