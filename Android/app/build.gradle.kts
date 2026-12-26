import java.util.Properties

// AlphaNote Android — Configuration du module application
// Stack : Kotlin 1.9+ / Jetpack Compose / Material 3 / Room / Coroutines

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("com.google.devtools.ksp")
}

// Signature de release : clé « release » d'AlphaNote décrite par
// ~/.alphanote/keystore.properties (hors dépôt) ou ALPHANOTE_KEYSTORE_PROPS.
// Jamais la clé de debug : sans clé de release valable, toute tâche qui
// produit ou installe un APK/AAB de release échoue (docs/ANDROID-SIGNING.md).
val keystorePropsFile = file(System.getenv("ALPHANOTE_KEYSTORE_PROPS") ?: "${System.getProperty("user.home")}/.alphanote/keystore.properties")
val keystoreProps = Properties().apply { if (keystorePropsFile.exists()) keystorePropsFile.inputStream().use { load(it) } }
val releaseStoreFile = keystoreProps.getProperty("storeFile")?.let { file(it) }
val releaseKeyProblem: String? = when {
    !keystorePropsFile.exists() -> "aucun fichier $keystorePropsFile"
    releaseStoreFile == null -> "storeFile absent de $keystorePropsFile"
    !releaseStoreFile.isFile -> "keystore introuvable : $releaseStoreFile"
    releaseStoreFile.name == "debug.keystore" || keystoreProps.getProperty("keyAlias") == "androiddebugkey" ->
        "$keystorePropsFile désigne la clé de debug Android ; une release exige la clé de release d'AlphaNote"
    listOf("storePassword", "keyAlias", "keyPassword").any { keystoreProps.getProperty(it).isNullOrBlank() } ->
        "storePassword, keyAlias ou keyPassword manquant dans $keystorePropsFile"
    else -> null
}
val hasReleaseKey = releaseKeyProblem == null

android {
    namespace = "be.cobaltfilms.alphanote"
    compileSdk = 34

    defaultConfig {
        applicationId = "be.cobaltfilms.alphanote"
        minSdk = 26
        targetSdk = 34
        // versionCode = major*10000 + minor*100 + patch (lisible, monotone).
        versionCode = 1200
        versionName = "0.12.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        vectorDrawables {
            useSupportLibrary = true
        }
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            // ML Kit (texte des images) copie ~11 Mo de bibliothèque native par
            // processeur : la release ne garde que les téléphones ARM (décision de
            // Paul, 22 décembre 2026). Le debug garde tous les processeurs (émulateurs).
            ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
            // Pas de repli sur la clé de debug : sans clé de release, la tâche
            // échoue avant l'emballage (voir gradle.taskGraph.whenReady plus bas).
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release") else null
        }
        debug {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.5"
    }

    // Le modèle TFLite est lu en mémoire projetée : pas de compression.
    androidResources { noCompress += "tflite" }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }

    testOptions {
        unitTests {
            isIncludeAndroidResources = false
        }
    }
}

// Les tests lisent les vecteurs communs aux plateformes (docs/vectors) : changer un
// vecteur doit relancer les tests, pas les laisser « à jour ».
tasks.withType<Test>().configureEach {
    inputs.files(fileTree(rootProject.projectDir.parentFile.resolve("docs/vectors")))
        .withPropertyName("sharedVectors")
}

// Un APK/AAB de release n'est produit, signé ou installé qu'avec la clé de
// release : jamais de repli silencieux sur la clé de debug, jamais d'APK non
// signé pris pour une release. Les tests (testReleaseUnitTest, lint) passent.
gradle.taskGraph.whenReady {
    val problem = releaseKeyProblem ?: return@whenReady
    val packaging = setOf(
        "assembleRelease", "bundleRelease", "packageRelease", "packageReleaseBundle",
        "packageReleaseUniversalApk", "signReleaseBundle", "installRelease"
    )
    val wanted = allTasks.filter { it.project == project && it.name in packaging }.map { it.name }
    if (wanted.isNotEmpty()) {
        throw GradleException(
            "Release Android refusée (${wanted.joinToString()}) : $problem. " +
                "Voir docs/ANDROID-SIGNING.md."
        )
    }
}

// ML Kit veut envoyer des statistiques d'usage par datatransport ; la déclaration
// de son transport (backend « cct ») est retirée du manifeste (AndroidManifest.xml).
// Ce contrôle échoue si une mise à jour de bibliothèque en ramène une : il tourne
// avant R8 (release) et avant les tests (debug).
abstract class CheckNoTelemetryBackend : DefaultTask() {
    @get:InputFile abstract val manifest: RegularFileProperty
    @get:OutputFile abstract val report: RegularFileProperty

    @TaskAction fun check() {
        val text = manifest.get().asFile.readText()
        val found = Regex("""android:name="(backend:[^"]+)"""").findAll(text).map { it.groupValues[1] }.toList()
        if (found.isNotEmpty()) {
            throw GradleException(
                "Le manifeste fusionné déclare un transport de statistiques (" + found.joinToString() + ") : " +
                    "ML Kit enverrait des données à Google. Retire-le dans AndroidManifest.xml (tools:node=\"remove\")."
            )
        }
        report.get().asFile.writeText("Aucun transport de statistiques déclaré.\n")
    }
}

androidComponents {
    onVariants { variant ->
        val name = variant.name.replaceFirstChar { it.uppercase() }
        tasks.register<CheckNoTelemetryBackend>("check${name}NoTelemetryBackend") {
            manifest.set(variant.artifacts.get(com.android.build.api.artifact.SingleArtifact.MERGED_MANIFEST))
            report.set(layout.buildDirectory.file("reports/telemetry/${variant.name}.txt"))
        }
    }
}

tasks.matching { it.name == "minifyReleaseWithR8" }.configureEach { dependsOn("checkReleaseNoTelemetryBackend") }
tasks.matching { it.name == "testDebugUnitTest" }.configureEach { dependsOn("checkDebugNoTelemetryBackend") }

dependencies {
    // Compose BOM — Material 3
    val composeBom = platform("androidx.compose:compose-bom:2024.02.00")
    implementation(composeBom)

    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation("androidx.navigation:navigation-compose:2.7.6")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.7.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.7.0")

    // Coroutines + Flow
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.7.3")

    // Room (SQLite)
    val roomVersion = "2.6.1"
    implementation("androidx.room:room-runtime:$roomVersion")
    implementation("androidx.room:room-ktx:$roomVersion")
    ksp("androidx.room:room-compiler:$roomVersion")

    // OkHttp (pour API devises + WebDAV)
    implementation("com.squareup.okhttp3:okhttp:4.12.0")

    // Kotlin JSON serialization (pour le parsing des réponses LLM)
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.6.2")

    // Core
    implementation("androidx.core:core-ktx:1.12.0")
    implementation("androidx.datastore:datastore-preferences:1.0.0")
    // Ouverture du coffre (notes sécurisées) par empreinte ou code de l'appareil.
    implementation("androidx.biometric:biometric:1.1.0")
    // biometric tire fragment 1.2.5, dont startActivityForResult refuse les
    // codes du sélecteur de photos (« lower 16 bits ») : l'app se fermait.
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    // Classifieur de mode embarqué (ml/train_tflite.py) : JEV devient facultatif.
    // LiteRT (ex-TensorFlow Lite) : bibliothèques alignées 16 Ko (Android 15+).
    implementation("com.google.ai.edge.litert:litert:1.4.0")
    // Texte des images (décision 10, lot F) : Google ML Kit, modèle latin EMBARQUÉ
    // dans l'APK (jamais « play-services-mlkit-text-recognition », qui télécharge
    // le modèle par les services Play). L'image et le texte ne quittent pas le
    // téléphone. ML Kit veut aussi envoyer des statistiques d'usage (sans image ni
    // texte) par datatransport : la déclaration de son seul transport (backend
    // « cct ») est retirée dans AndroidManifest.xml, elles sont jetées. (Exclure
    // la bibliothèque du backend casse R8 : ML Kit cite CCTDestination.)
    implementation("com.google.mlkit:text-recognition:16.0.1")

    // Tests unitaires
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20231013") // org.json réel dans les tests JVM (sinon « not mocked »)
    testImplementation("org.jetbrains.kotlin:kotlin-test:1.9.20")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.7.3")

    // Tests UI Compose
    androidTestImplementation(composeBom)
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.1.5")

    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
