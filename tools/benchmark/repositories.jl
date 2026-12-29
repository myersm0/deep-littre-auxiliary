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

repository_state() = Dict{String, Any}(
	"deep_littre_commit" => commit(deep_littre_root),
	"deep_littre_dirty" => is_dirty(deep_littre_root),
	"auxiliary_commit" => commit(repository_root),
	"auxiliary_dirty" => is_dirty(repository_root),
)

any_dirty(state::Dict{String, Any}) =
	state["deep_littre_dirty"] || state["auxiliary_dirty"]
