// For the builds on GitHub (.github/workflows/app-builds.yml): takes what's on Maven Central
// from Google's copy of it. Maven Central itself refuses GitHub's machines at busy times
// ("429 Too Many Requests"), and Gradle's plugin portal sends them there too.
fun RepositoryHandler.useCopy() = withType<MavenArtifactRepository>().configureEach {
    if (url.host == "repo.maven.apache.org") setUrl("https://maven-central.storage-download.googleapis.com/maven2/")
}

beforeSettings {
    pluginManagement.repositories {
        useCopy()
        // Before the portal, which is all there is when a build names none, as Flutter's own.
        mavenCentral()
        gradlePluginPortal()
    }
    dependencyResolutionManagement.repositories.useCopy()
}
beforeProject {
    buildscript.repositories.useCopy()
    repositories.useCopy()
}
