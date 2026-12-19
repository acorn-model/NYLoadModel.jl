# Package folders as lazy artifacts of one of NYLoadModel.jl's GitHub releases and bind them in Artifacts.toml.
#
# Usage: julia --project=. scripts/publish_artifacts.jl <release tag> <tarball dir> <name>=<folder> [...]
#
# Each <folder> holds the files of one artifact and a NOTICE.md giving their sources, terms and the commit and
# settings that produced them. For each, the script copies the folder into the local artifact store, writes
# <tarball dir>/<name>.tar.gz and binds <name> in the repository's Artifacts.toml as a lazy artifact downloaded from
# https://github.com/acorn-model/NYLoadModel.jl/releases/download/<release tag>/<name>.tar.gz, replacing any
# entry of that name. Upload the tarballs to the release with that tag before publishing it.
using Pkg.Artifacts

const RELEASES = "https://github.com/acorn-model/NYLoadModel.jl/releases/download"

function publish(tag::AbstractString, out::AbstractString, specs)
    toml = joinpath(dirname(@__DIR__), "Artifacts.toml")
    mkpath(out)
    for spec in specs
        occursin('=', spec) || error("expected <name>=<folder>, got $spec")
        name, dir = split(spec, '='; limit=2)
        isfile(joinpath(dir, "NOTICE.md")) || error("$dir has no NOTICE.md")
        hash = create_artifact() do path
            for f in readdir(dir)
                cp(joinpath(dir, f), joinpath(path, f))
            end
        end
        tarball = joinpath(out, "$name.tar.gz")
        sha = archive_artifact(hash, tarball)
        bind_artifact!(toml, name, hash; download_info=[("$RELEASES/$tag/$name.tar.gz", sha)], lazy=true,
                       force=true)
        println("$name: git-tree-sha1 $(bytes2hex(hash.bytes)), $(round(filesize(tarball) / 2^20; digits=1)) MB, ",
                "sha256 $sha")
    end
end

length(ARGS) >= 3 || error("usage: julia --project=. scripts/publish_artifacts.jl <release tag> <tarball dir> " *
                           "<name>=<folder> [...]")
publish(ARGS[1], ARGS[2], ARGS[3:end])
