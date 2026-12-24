plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// Both clients use the same public app configuration. No provider credentials belong here.
val configFile = rootProject.file("../ios-swift/Configuration/Public.supabase.example.xcconfig")
val appConfig = if (configFile.isFile) configFile.readLines().filter { it.contains(" = ") }
    .associate { it.substringBefore(" = ").trim() to it.substringAfter(" = ").trim().replace("/$()/", "//") } else emptyMap()
fun publicConfig(key: String): String =
    providers.gradleProperty(key).orNull ?: appConfig[key].orEmpty()

val brandDir = layout.buildDirectory.dir("generated/maxBrand/res")
val importBrand by tasks.registering(Copy::class) {
    from(rootProject.file("../ios-swift/Sources/SharedBrand/BrandAssets.xcassets/MaxLogo.imageset/MaxLogo.png"))
    into(brandDir.map { it.dir("drawable-nodpi") })
    rename { "max_logo.png" }
}

android {
    namespace = "com.gindausd.max"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.gindausd.max"
        minSdk = 26
        targetSdk = 35
        versionCode = 2
        versionName = "1.0.1"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        listOf("MAX_API_BASE_URL", "SUPABASE_URL", "SUPABASE_ANON_KEY").forEach { key ->
            val value = publicConfig(key)
            require(value.isEmpty() || if (key == "SUPABASE_ANON_KEY")
                value.matches(Regex("sb_publishable_[A-Za-z0-9_-]+"))
                else value.matches(Regex("https://[A-Za-z0-9./_-]+")))
            buildConfigField("String", key, "\"$value\"")
        }
    }

    sourceSets["main"].res.srcDir(brandDir)
    buildTypes {
        debug {
            applicationIdSuffix = ".brainpreview"
            versionNameSuffix = "-preview"
        }
        release {
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.10"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.04.00")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.7.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.7.0")
    implementation("androidx.navigation:navigation-compose:2.7.7")
    implementation("androidx.datastore:datastore-preferences:1.1.1")
    implementation("androidx.work:work-runtime-ktx:2.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.6.3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.android.billingclient:billing-ktx:6.2.0")
    implementation("androidx.glance:glance-appwidget:1.0.0")
    implementation("androidx.glance:glance-material3:1.0.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    androidTestImplementation(composeBom)
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    debugImplementation("androidx.compose.ui:ui-tooling")
}

tasks.named("preBuild") { dependsOn(importBrand) }
