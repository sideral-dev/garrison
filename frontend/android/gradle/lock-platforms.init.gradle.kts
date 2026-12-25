// Used only by `make -C frontend gradle-lock`, as its second step.
//
// A build resolves the artifacts of the machine it runs on: the Android Gradle plugin
// asks for `aapt2-<version>-osx.jar` on macOS, `-linux.jar` on Linux (CI) and
// `-windows.jar` on Windows. Gradle records only what a build resolved, so metadata
// written on one system would fail the build on the others. The task below reads
// verification-metadata.xml as the builds of the first step left it, and resolves every
// artifact named for one operating system once more for the two others, from the
// repositories of the app. Run with `--write-verification-metadata sha256`, that adds
// their checksums to the file.

import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element

val systems = listOf("linux", "osx", "windows")

fun Element.children(tag: String): List<Element> =
    getElementsByTagName(tag).let { nodes -> (0 until nodes.length).map { nodes.item(it) as Element } }

/** `group:name:version:system@extension` for the other systems of every artifact named for one. */
fun otherSystems(metadata: File): List<String> =
    DocumentBuilderFactory
        .newInstance()
        .newDocumentBuilder()
        .parse(metadata)
        .documentElement
        .children("component")
        .flatMap { component ->
            val group = component.getAttribute("group")
            val name = component.getAttribute("name")
            val version = component.getAttribute("version")
            val pattern = Regex("${Regex.escape("$name-$version")}-(${systems.joinToString("|")})\\.(\\w+)")
            component.children("artifact").flatMap { artifact ->
                val match = pattern.matchEntire(artifact.getAttribute("name"))
                if (match == null) {
                    emptyList()
                } else {
                    (systems - match.groupValues[1]).map { "$group:$name:$version:$it@${match.groupValues[2]}" }
                }
            }
        }.distinct()
        .sorted()

gradle.projectsEvaluated {
    // Only in the app's own build, not in the one it includes (Flutter's Gradle plugin).
    if (gradle.parent == null) {
        val app = rootProject.project(":app")
        val metadata = rootProject.file("gradle/verification-metadata.xml")
        val others =
            (if (metadata.isFile) otherSystems(metadata) else emptyList()).associateWith { notation ->
                app.configurations
                    .detachedConfiguration(app.dependencies.create(notation))
                    .apply { isTransitive = false }
            }
        app.tasks.register("lockOtherPlatforms") {
            description = "Resolves the artifacts of the other operating systems, for verification-metadata.xml."
            doLast {
                if (!metadata.isFile) {
                    throw GradleException("${metadata.path} is missing: run the builds with --write-verification-metadata first.")
                }
                others.forEach { (notation, configuration) ->
                    configuration.files.forEach { logger.lifecycle("lockOtherPlatforms: $notation (${it.name})") }
                }
                logger.lifecycle("lockOtherPlatforms: ${others.size} artifacts of other operating systems resolved")
            }
        }
    }
}
