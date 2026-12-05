// CI 专用 Gradle init script：将 Maven Central 流量优先路由到 Google 镜像，
// 避免 GitHub Actions 共享出口 IP 触发 repo.maven.apache.org 的 HTTP 429/403 限流。
//
// 1. 原地将所有 settings / buildscript / allprojects 中指向 Maven Central 的仓库改写为
//    Google 镜像，并把原始 Maven Central 追加到仓库列表末尾作兜底（镜像同步约有 1 天延迟）。
// 2. 对未显式声明 pluginManagement.repositories 的 build（如 Flutter 的 included build
//    flutter_tools/gradle），在 settingsEvaluated 阶段补上镜像优先的仓库链，避免
//    Gradle Plugin Portal 将 Kotlin 等传递依赖 303 重定向回 repo.maven.apache.org。

import org.gradle.api.artifacts.dsl.RepositoryHandler
import org.gradle.api.artifacts.repositories.MavenArtifactRepository

val centralRegex = Regex("^https://(repo\\.maven\\.apache\\.org|repo1\\.maven\\.org)/maven2/?")
val mirrorUrl = "https://maven-central.storage-download.googleapis.com/maven2/"
val fallbackName = "mavenCentralBehindMirror"

fun addFallback(repositories: RepositoryHandler) {
    repositories.maven {
        name = fallbackName
        setUrl("https://repo.maven.apache.org/maven2/")
    }
}

fun routeToMirror(repositories: RepositoryHandler) {
    var hasFallback = false
    // 使用 all 而非 configureEach：configureEach 内不允许增删或调整仓库顺序。
    repositories.all {
        if (name == fallbackName) return@all
        if (this is MavenArtifactRepository) {
            val currentUrl = url.toString()
            if (centralRegex.containsMatchIn(currentUrl)) {
                setUrl(centralRegex.replaceFirst(currentUrl, mirrorUrl))
                if (!hasFallback) {
                    hasFallback = true
                    addFallback(repositories)
                    return@all
                }
            }
        }
        val fallback = repositories.findByName(fallbackName)
        if (hasFallback && fallback != null && repositories.lastOrNull() !== fallback) {
            repositories.remove(fallback)
            repositories.add(fallback)
        }
    }
}

beforeSettings {
    routeToMirror(buildscript.repositories)
    routeToMirror(pluginManagement.repositories)
    routeToMirror(dependencyResolutionManagement.repositories)
}

settingsEvaluated {
    if (pluginManagement.repositories.isEmpty()) {
        pluginManagement.repositories {
            maven {
                name = "googleMavenCentralMirror"
                setUrl(mirrorUrl)
            }
            google()
            gradlePluginPortal()
            addFallback(this)
        }
    }
}

allprojects {
    routeToMirror(buildscript.repositories)
    routeToMirror(repositories)
}
