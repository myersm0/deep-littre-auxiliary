const repository_root = normpath(joinpath(@__DIR__, "..", ".."))
const deep_littre_root = pkgdir(DeepLittre)

const default_patches = joinpath(deep_littre_root, "patches", "patches.toml")

function checked_patches(path::AbstractString)::Union{Nothing, String}
	path == "none" && return nothing
	isfile(path) || error("no patch file at $(path); use --patches none to read unpatched")
	return path
end

function git_value(root::AbstractString, command::Cmd)::String
	try
		return cd(root) do
			String(strip(read(pipeline(command; stderr = devnull), String)))
		end
	catch
		return "unknown"
	end
end

commit(root::AbstractString) = git_value(root, `git rev-parse HEAD`)

is_dirty(root::AbstractString) = !isempty(git_value(root, `git status --porcelain`))

function code_label(root::AbstractString)::String
	edits = git_value(root, `git status --porcelain --untracked-files=no`)
	return first(commit(root), 7) * (isempty(edits) ? "" : "-dirty")
end

# Pkg installs a branch without its git history, so only its tree hash is known
struct InstalledBranch
	branch::String
	tree::String
end

struct Checkout
	root::String
end

function deep_littre_source(
	manifest_path::AbstractString = joinpath(repository_root, "Manifest.toml"),
)::Union{InstalledBranch, Checkout}
	entry = only(TOML.parsefile(manifest_path)["deps"]["DeepLittre"])
	haskey(entry, "path") && return Checkout(deep_littre_root)
	return InstalledBranch(entry["repo-rev"], entry["git-tree-sha1"])
end

source_state(source::Checkout) = Dict{String, Any}(
	"deep_littre_commit" => commit(source.root),
	"deep_littre_dirty" => is_dirty(source.root),
)

source_state(source::InstalledBranch) = Dict{String, Any}(
	"deep_littre_branch" => source.branch,
	"deep_littre_tree" => source.tree,
	"deep_littre_dirty" => false,
)

code_label(source::Checkout) = code_label(source.root)
code_label(source::InstalledBranch) = "tree-$(first(source.tree, 7))"

const deep_littre_state_keys = (
	"deep_littre_commit", "deep_littre_branch", "deep_littre_tree", "deep_littre_dirty",
)

repository_state() = merge(
	source_state(deep_littre_source()),
	Dict{String, Any}(
		"auxiliary_commit" => commit(repository_root),
		"auxiliary_dirty" => is_dirty(repository_root),
	),
)

any_dirty(state::Dict{String, Any}) =
	state["deep_littre_dirty"] || state["auxiliary_dirty"]
