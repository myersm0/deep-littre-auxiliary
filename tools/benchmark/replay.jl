using ArgParse
using Dates
using JSON
using SHA
using TOML
using DeepLittre
using DeepLittre: Source, Census, Adjudication
using DeepLittre.Adjudication: ProjectedSpan

include("repositories.jl")
include("answers.jl")
include("rules.jl")
include("runs.jl")
include("annotation.jl")

function settings()
	specification = ArgParseSettings(
		description = "Pass a run's saved answers through the present code again, " *
			"without calling the model, and compare the records.",
	)

	@add_arg_table! specification begin
		"source_dir"
			required = true
		"run_dir"
			help = "a run directory written by predict.jl; it is only read"
			required = true
		"--sample-dir"
			help = "default: the sample directory whose predictions/ holds the run"
			default = nothing
		"--output"
			help = "default <run_dir>__replay-<deep-littre commit>-<auxiliary commit>, " *
				"with -dirty after a commit whose checkout has uncommitted edits, and " *
				"tree-<hash> for a deep-littre that Pkg installed from a branch"
			default = nothing
		"--against"
			help = "compare with this run or replay instead of with run_dir itself"
			default = nothing
		"--patches"
			default = default_patches
	end

	return parse_args(specification)
end

# ===== the saved run =====

const Response = Dict{String, Any}

without_thinking(response) =
	Response(pair for pair in response if first(pair) != "thinking")

function read_attempts(run_dir::AbstractString)::Dict{String, Vector{Response}}
	attempts = Dict{String, Vector{Response}}()
	for line in eachline(joinpath(run_dir, "responses.jsonl"))
		isempty(strip(line)) && continue
		response = without_thinking(JSON.parse(line))
		response["status"] in not_attempted && continue
		push!(get!(attempts, response["item_id"], Response[]), response)
	end
	return attempts
end

const Records = Vector{Adjudication.ExaminationRecord}

function read_block_records(run_dir::AbstractString)
	records = Dict{Tuple{String, Int, Int}, Records}()
	for line in eachline(joinpath(run_dir, "records.jsonl"))
		isempty(strip(line)) && continue
		record = Adjudication.read_record(line)
		anchor = Adjudication.anchor_key(record.source)
		push!(get!(records, anchor, Records()), record)
	end
	return records
end

# ===== what became of a block =====

struct Committed
	records::Records
	attempt::Int
end

struct Failed
	status::String
end

struct Skipped
	status::String
end

const Fate = Union{Committed, Failed, Skipped}

function original_fate(attempts::Vector{Response}, records::Records)::Fate
	settled = findfirst(response -> response["status"] == "committed", attempts)
	if isnothing(settled)
		status = last(attempts)["status"]
		return status in skipped_statuses ? Skipped(status) : Failed(status)
	end
	isempty(records) && error("$(first(attempts)["item_id"]) committed without a record")
	return Committed(records, settled)
end

function replayed_rule(harness, pass, item, name::AbstractString)::CommitResult
	rule = deciding_rule(RuleInput(item))
	isnothing(rule) && return CommitResult("rule_no_longer_applies", name, nothing)
	return CommitResult("committed", "", committed_rule(harness, pass, item, rule))
end

function replayed_attempt(harness, pass, item, response, decision_procedure)
	haskey(response, "rule") &&
		return replayed_rule(harness, pass, item, response["rule"])
	return committed_answer(harness, pass, item, response["content"]; decision_procedure)
end

replayed_response(response::Response, result::CommitResult) = merge(
	response,
	Response(
		"status" => result.status,
		"outcome" => outcome_name(result.record),
		"detail" => result.detail,
	),
)

function replayed_fate(harness, pass, item, attempts, decision_procedure)
	responses = Response[]
	for (number, response) in enumerate(attempts)
		if response["status"] in skipped_statuses
			push!(responses, response)
			continue
		end
		result = replayed_attempt(harness, pass, item, response, decision_procedure)
		push!(responses, replayed_response(response, result))
		isnothing(result.record) || return Committed([result.record], number), responses
	end
	status = last(responses)["status"]
	fate = status in skipped_statuses ? Skipped(status) : Failed(status)
	return fate, responses
end

function replayed_fate(harness, pass, item::Unavailable, attempts, decision_procedure)
	response = Response(
		key => first(attempts)[key] for key in ("item_id", "rank", "surface_sha256")
	)
	return Skipped(item.status), [merge(response, Response("status" => item.status))]
end

# ===== comparing the two =====

function without_ids(record::Adjudication.ExaminationRecord)
	fields = JSON.parse(record_line(record))
	foreach(key -> delete!(fields, key), ("record_id", "created"))
	foreach(assertion -> delete!(assertion, "node_id"), fields["assertions"])
	return JSON.json(fields)
end

const unchanged = ("same record", "same failure", "skipped in both")

function change(before::Committed, after::Committed)::String
	replayed = without_ids(only(after.records))
	same = any(record -> without_ids(record) == replayed, before.records)
	same && return "same record"
	after.attempt < before.attempt && return "an earlier attempt commits now"
	after.attempt > before.attempt && return "a later attempt commits now"
	return "same attempt, different record"
end

change(before::Failed, after::Failed) =
	before.status == after.status ? "same failure" : "fails for another reason"

change(::Failed, ::Committed) = "failed before, commits now"
change(::Committed, ::Failed) = "committed before, fails now"
change(::Skipped, ::Skipped) = "skipped in both"
change(before::Fate, after::Fate) = "skipped in one of the two"

shown(fate::Union{Failed, Skipped}, target) = fate.status

function shown(fate::Committed, target)
	record = last(fate.records)
	isempty(record.assertions) && return String(record.outcome)
	return annotated(target, record)
end

target_text(item::Adjudication.AdjudicationItem) = item.projection.text
target_text(::Unavailable) = ""

# ===== what to look out for in a record =====

glosses_of(assertion) = filter(part -> part.name == "gloss", assertion.constituents)

starts_with_gloss(assertion) = argmin(
	part -> part.span.start_byte, assertion.constituents,
).name == "gloss"

is_inside(inner, outer) =
	inner !== outer && Adjudication.projected_covers(outer.span, inner.span)

const traits = (
	"a form inside a gloss" => record -> any(
		is_inside(inner, outer)
		for outer in record.assertions for inner in record.assertions
	),
	"a form with several glosses" =>
		record -> any(node -> length(glosses_of(node)) > 1, record.assertions),
	"a gloss before its form" => record -> any(starts_with_gloss, record.assertions),
)

traits_of(fate::Fate) = String[]

traits_of(fate::Committed) =
	[name for (name, has_trait) in traits if has_trait(only(fate.records))]

# ===== protected samples stay out of the listings =====

const BlockKey = Tuple{String, String}

block_key(sample_item::SampleItem)::BlockKey =
	(first(sample_item.anchor), sample_item.surface_sha256)

function protected_sample_dirs(
	samples_dir::AbstractString = joinpath(repository_root, "benchmark", "samples"),
)::Vector{String}
	isdir(samples_dir) ||
		error("no samples at $(samples_dir), so protected blocks can't be told apart")
	sample_dirs = filter(readdir(samples_dir; join = true)) do sample_dir
		manifest_path = joinpath(sample_dir, "manifest.toml")
		isfile(manifest_path) || return false
		return TOML.parsefile(manifest_path)["role"] in ("protected", "final")
	end
	isempty(sample_dirs) && error("no protected or final sample in $(samples_dir)")
	return sample_dirs
end

function protected_blocks(sample_dirs::Vector{String})::Set{BlockKey}
	return Set(
		block_key(sample_item)
		for sample_dir in sample_dirs for sample_item in sample_items(sample_dir)
	)
end

function list_change(io::IO, sample_item, item, kind, before, after)
	target = target_text(item)
	heading = join([kind; traits_of(after)], "; ")
	println(io, "[$(sample_item.rank)] $(sample_item.item_id)  $(heading)")
	for (label, fate) in (("before", before), ("after", after))
		println(io, "  $(label)")
		print_wrapped(io, "    ", shown(fate, target))
	end
	println(io)
	return nothing
end

function list_trait(io::IO, sample_item, item, trait, fate)
	println(io, "[$(sample_item.rank)] $(sample_item.item_id)  $(trait)")
	print_wrapped(io, "    ", shown(fate, target_text(item)))
	println(io)
	return nothing
end

# ===== the replay's own run directory =====

const run_provenance = (
	"repository_commit", "repository_dirty", deep_littre_state_keys...,
	"auxiliary_commit", "auxiliary_dirty", "julia_version", "started_utc",
)

function replay_header(run_dir::AbstractString, header)
	is_provenance(pair) = first(pair) in run_provenance
	original_run = merge(
		filter(is_provenance, header),
		Dict(
			"directory" => basename(run_dir),
			"responses_sha256" =>
				bytes2hex(open(sha256, joinpath(run_dir, "responses.jsonl"))),
		),
	)
	return merge(
		filter(!is_provenance, header),
		repository_state(),
		Dict(
			"julia_version" => string(VERSION),
			"started_utc" => string(now(UTC)),
			"original_run" => original_run,
		),
	)
end

mutable struct Progress
	const total::Int
	const started::Float64
	reported::Float64
end

Progress(total::Int) = Progress(total, time(), time())

function report!(progress::Progress, done::Int)
	due = time() - progress.reported >= 5 || done == progress.total
	due || return nothing
	progress.reported = time()
	rate = done / max(time() - progress.started, 1e-9)
	println(
		"$(done)/$(progress.total)  $(round(Int, rate)) blocks/s  ",
		"eta $(round(Int, (progress.total - done) / rate)) s",
	)
	return nothing
end

struct Tally
	changes::Dict{String, Int}
	traits::Dict{String, Int}
	hidden::Base.RefValue{Int}
end

Tally() = Tally(Dict{String, Int}(), Dict{String, Int}(), Ref(0))

increment!(counts::Dict{String, Int}, key) = counts[key] = get(counts, key, 0) + 1

print_counts(io::IO, counts) = foreach(counts) do (name, count)
	println(io, "  $(rpad(name, 34)) $(lpad(count, 7))")
end

function summarize(io::IO, tally::Tally, duplicated::Int)
	changes = tally.changes
	print_counts(io, sort(collect(changes); by = last, rev = true))
	differing = sum(
		(count for (kind, count) in changes if !(kind in unchanged)); init = 0,
	)
	println(io, "\n$(differing) of $(sum(values(changes); init = 0)) blocks differ")
	tally.hidden[] == 0 || println(
		io, "$(tally.hidden[]) of them are in protected samples and not listed",
	)
	duplicated == 0 || println(
		io, "$(duplicated) blocks have more than one original record; any may match",
	)
	println(io, "\nblocks whose record has, changed or not:")
	print_counts(io, [name => get(tally.traits, name, 0) for (name, _) in traits])
	return nothing
end

function replay(
	harness, pass, sample_dir, run_dir, output_dir;
	against::AbstractString = run_dir, protected::Set{BlockKey},
)::Dict{String, Int}
	ispath(output_dir) && error("$(output_dir) already exists; not touching it")
	header = TOML.parsefile(joinpath(run_dir, "run.toml"))
	attempts = read_attempts(run_dir)
	earlier_attempts = read_attempts(against)
	earlier_records = read_block_records(against)
	answered = filter(
		sample_item -> haskey(attempts, sample_item.item_id), sample_items(sample_dir),
	)
	all(sample_item -> haskey(earlier_attempts, sample_item.item_id), answered) ||
		error("$(against) does not cover every block of $(run_dir)")

	mkpath(output_dir)
	open(joinpath(output_dir, "run.toml"), "w") do io
		TOML.print(io, replay_header(run_dir, header); sorted = true)
	end
	output_io(name) = open(joinpath(output_dir, name), "w")
	records_io = output_io("records.jsonl")
	responses_io = output_io("responses.jsonl")
	changes_io = output_io("changes.txt")
	traits_io = output_io("traits.txt")

	tally = Tally()
	progress = Progress(length(answered))
	try
		for (done, sample_item) in enumerate(answered)
			item = sampled_item(harness, pass, sample_item)
			before = original_fate(
				earlier_attempts[sample_item.item_id],
				get(earlier_records, sample_item.anchor, Records()),
			)
			after, responses = replayed_fate(
				harness, pass, item, attempts[sample_item.item_id],
				header["decision_procedure"],
			)
			after isa Committed && println(records_io, record_line(only(after.records)))
			foreach(response -> println(responses_io, JSON.json(response)), responses)

			is_protected = block_key(sample_item) in protected
			for trait in traits_of(after)
				increment!(tally.traits, trait)
				is_protected || list_trait(traits_io, sample_item, item, trait, after)
			end
			kind = change(before, after)
			increment!(tally.changes, kind)
			if !(kind in unchanged)
				if is_protected
					tally.hidden[] += 1
				else
					list_change(changes_io, sample_item, item, kind, before, after)
				end
			end
			report!(progress, done)
		end
	finally
		foreach(close, (records_io, responses_io, changes_io, traits_io))
	end

	duplicated = count(records -> length(records) > 1, values(earlier_records))
	open(joinpath(output_dir, "summary.txt"), "w") do io
		summarize(io, tally, duplicated)
	end
	return tally.changes
end

function main()
	arguments = settings()
	run_dir = rstrip(abspath(arguments["run_dir"]), '/')
	sample_dir = something(arguments["sample-dir"], dirname(dirname(run_dir)))
	output_dir = something(
		arguments["output"],
		"$(run_dir)__replay-$(code_label(deep_littre_source()))-$(code_label(repository_root))",
	)
	manifest = TOML.parsefile(joinpath(sample_dir, "manifest.toml"))
	header = TOML.parsefile(joinpath(run_dir, "run.toml"))
	header["sample_id"] == manifest["sample_id"] || error(
		"$(run_dir) is a run over $(header["sample_id"]), not $(manifest["sample_id"])",
	)
	pass = Adjudication.pass_definition(manifest["pass"])
	isnothing(pass) && error("unknown adjudication pass: $(manifest["pass"])")
	pass.pass_version == manifest["pass_version"] ||
		error("sample was drawn under $(pass.pass) v$(manifest["pass_version"])")

	against = rstrip(abspath(something(arguments["against"], run_dir)), '/')
	println("deep-littre: $(deep_littre_root) at $(code_label(deep_littre_source()))")
	println("deep-littre-auxiliary: at $(code_label(repository_root))")
	println("comparing with $(basename(against))")
	println("kept out of the listing: ", join(basename.(protected_sample_dirs()), ", "))
	println("loading corpus…")
	documents = Source.read_corpus(
		arguments["source_dir"]; patches_path = checked_patches(arguments["patches"]),
	)
	harness = Adjudication.Harness(
		documents, Census.census(documents), Adjudication.Store(mktempdir()),
	)
	println("reading $(basename(run_dir))…")
	replay(
		harness, pass, sample_dir, run_dir, output_dir;
		against, protected = protected_blocks(protected_sample_dirs()),
	)

	println("\n", read(joinpath(output_dir, "summary.txt"), String))
	println("output: $(output_dir)")
	return nothing
end

if abspath(PROGRAM_FILE) == @__FILE__
	main()
end
