allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val androidBuild = rootProject.layout.projectDirectory.dir("../build")
rootProject.layout.buildDirectory.set(androidBuild)
subprojects {
    project.layout.buildDirectory.set(androidBuild.dir(project.name))
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    // Keep desktop builds intact.
    delete(subprojects.map { it.layout.buildDirectory })
}
