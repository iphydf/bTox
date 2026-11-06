allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// Kotlin 2.5 dropped languageVersion 2.0; bump older plugin subprojects
// (e.g. unifiedpush_android 3.5.1) to the minimum supported 2.2.
subprojects {
    tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinJvmCompile>().configureEach {
        compilerOptions {
            val minVer = org.jetbrains.kotlin.gradle.dsl.KotlinVersion.KOTLIN_2_2
            if (languageVersion.orNull != null && languageVersion.get() < minVer) {
                languageVersion.set(minVer)
            }
            if (apiVersion.orNull != null && apiVersion.get() < minVer) {
                apiVersion.set(minVer)
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
