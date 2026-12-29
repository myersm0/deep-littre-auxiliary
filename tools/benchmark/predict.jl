using ArgParse
using Dates
using Downloads
using JSON
using SHA
using TOML
using DeepLittre
using DeepLittre: Source, Census, Adjudication
using DeepLittre.Adjudication: ProjectedSpan

include("repositories.jl")
include("answers.jl")

function settings()
	specification = ArgParseSettings()

	@add_arg_table! specification begin
		"source_dir"
			required = true
		"sample_dir"
			required = true
		"prompt"
			help = "prompt file (TOML)"
			required = true
		"--model"
			required = true
		"--backend"
			help = "ollama or anthropic"
			default = "ollama"
		"--output"
			help = "run directory; default <sample_dir>/predictions/<prompt>__<model>"
			default = nothing
		"--endpoint"
			help = "default: the backend's usual address"
			default = nothing
		"--temperature"
			help = "ollama only"
			arg_type = Float64
			default = 0.0
		"--seed"
			help = "ollama only"
			arg_type = Int
			default = 0
		"--retries"
			help = "further attempts after an authoring failure"
			arg_type = Int
			default = 1
		"--retry-temperature"
			help = "ollama only: temperature of further attempts, each with the next seed"
			arg_type = Float64
			default = 0.6
		"--context-length"
			help = "ollama only: num_ctx"
			arg_type = Int
			default = 8192
		"--max-answer-tokens"
			help = "including any thinking; default 1024 for ollama, 16000 for anthropic"
			arg_type = Int
			default = nothing
		"--timeout"
			help = "seconds to wait for one answer, including loading the model"
			arg_type = Float64
			default = 1800.0
		"--answer-order"
			help = "order of the answer's properties: nodes-first, as in every run " *
				"before this option, or outcome-first, as in the prompt's examples"
			default = "nodes-first"
		"--think"
			help = "ollama only: on, off, low, medium, high, or model-default; " *
				"gpt-oss takes only the levels"
			default = "model-default"
		"--effort"
			help = "anthropic only: low, medium, high, xhigh, max, or model-default"
			default = "model-default"
		"--limit"
			help = "stop after this many items; 0 runs them all"
			arg_type = Int
			default = 0
		"--patches"
			default = default_patches
	end

	return parse_args(specification)
end

# ===== prompt =====

const placeholders = (
	"headword", "entry_nature", "rubrique", "kind", "target", "markers", "context",
)

struct Prompt
	path::String
	name::String
	system::String
	user::String
	examples::Vector{Dict{String, Any}}
	sha256::String
end

function read_prompt(path::AbstractString)::Prompt
	parsed = TOML.parsefile(path)
	for field in ("name", "system", "user")
		haskey(parsed, field) || error("$(path): prompt has no $(repr(field))")
	end
	examples = Dict{String, Any}[example for example in get(parsed, "example", [])]
	for (index, example) in enumerate(examples)
		haskey(example, "answer") || error("$(path): example $(index) has no answer")
		try
			parse_answer(example["answer"])
		catch failure
			failure isa UnusableAnswer || rethrow()
			error("$(path): example $(index) answer is unusable: $(failure.reason)")
		end
		fill_template(parsed["user"], template_values(example))
	end
	return Prompt(
		path,
		parsed["name"],
		parsed["system"],
		parsed["user"],
		examples,
		bytes2hex(sha256(read(path))),
	)
end

function fill_template(template::AbstractString, values::Dict{String, String})::String
	return replace(template, r"\{\{(\w+)\}\}" => function (placeholder)
		name = match(r"\{\{(\w+)\}\}", placeholder)[1]
		haskey(values, name) ||
			error("unknown placeholder {{$(name)}}; known: $(join(placeholders, ", "))")
		return values[name]
	end)
end

marker_label(marker) =
	isnothing(marker.type) ? marker.element : "$(marker.element)=$(marker.type)"

function template_values(item::Adjudication.AdjudicationItem)::Dict{String, String}
	return Dict(
		"headword" => item.headword,
		"entry_nature" => join(item.entry_nature, "; "),
		"rubrique" => something(item.rubrique, ""),
		"kind" => Census.kind_name(item.block.kind),
		"target" => item.projection.text,
		"markers" => join(
			("$(marker_label(marker)): $(marker.text)" for marker in item.markers),
			"\n",
		),
		"context" => join(
			("$(context.role): $(context.text)" for context in item.context), "\n",
		),
	)
end

template_values(example::Dict{String, Any})::Dict{String, String} =
	Dict(name => string(get(example, name, "")) for name in placeholders)

user_message(prompt::Prompt, source) =
	fill_template(prompt.user, template_values(source))

message(role::AbstractString, content::AbstractString) =
	Dict("role" => role, "content" => content)

function conversation(prompt::Prompt, item::Adjudication.AdjudicationItem)
	messages = [message("system", prompt.system)]
	for example in prompt.examples
		push!(messages, message("user", user_message(prompt, example)))
		push!(messages, message("assistant", strip(example["answer"])))
	end
	push!(messages, message("user", user_message(prompt, item)))
	return messages
end

# ===== the schema of an answer =====

struct NodesFirst end
struct OutcomeFirst end

const answer_orders = Dict("nodes-first" => NodesFirst(), "outcome-first" => OutcomeFirst())

function answer_order(name::AbstractString)
	haskey(answer_orders, name) ||
		error("--answer-order must be one of $(join(sort(collect(keys(answer_orders))), ", "))")
	return answer_orders[name]
end

function check_answer_order(arguments)
	answer_order(arguments["answer-order"])
	return nothing
end

# NamedTuples keep their order when written, where JSON.jl sorts a Dict's keys;
# keywords stay alphabetical so that nodes-first sends what earlier runs sent
const outcome_schema = (enum = ["positive", "negative", "unresolved"], type = "string")

const nodes_schema = (
	items = (
		properties = (
			forms = (items = (type = "string",), type = "array"),
			gloss = (type = "string",),
		),
		required = ["forms", "gloss"],
		type = "object",
	),
	type = "array",
)

answer_properties(::NodesFirst) = (nodes = nodes_schema, outcome = outcome_schema)

answer_properties(::OutcomeFirst) = (outcome = outcome_schema, nodes = nodes_schema)

answer_schema(order) = (
	properties = answer_properties(order),
	required = ["outcome", "nodes"],
	type = "object",
)

# ===== talking to the model =====

struct Ollama end
struct Anthropic end

const backends = Dict("ollama" => Ollama(), "anthropic" => Anthropic())

backend_name(::Ollama) = "ollama"
backend_name(::Anthropic) = "anthropic"

function patient_downloader()::Downloads.Downloader
	downloader = Downloads.Downloader()
	downloader.easy_hook = (easy, info) ->
		Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_LOW_SPEED_TIME, 0)
	return downloader
end

const downloader = patient_downloader()

struct ModelReply
	content::String
	thinking::String
	stop_reason::String
	hit_token_limit::Bool
	prompt_tokens::Int
	cache_write_tokens::Int
	cache_read_tokens::Int
	answer_tokens::Int
end

include("ollama.jl")
include("anthropic.jl")
include("rules.jl")

function attempt_arguments(::Ollama, arguments, number::Int)
	number == 1 && return arguments
	return merge(arguments, Dict{String, Any}(
		"temperature" => arguments["retry-temperature"],
		"seed" => arguments["seed"] + number - 1,
	))
end

attempt_arguments(::Anthropic, arguments, number::Int) = arguments

attempt_provenance(::Ollama, arguments, number::Int) = Dict{String, Any}(
	"attempt" => number,
	"temperature" => arguments["temperature"],
	"seed" => arguments["seed"],
)

attempt_provenance(::Anthropic, arguments, number::Int) =
	Dict{String, Any}("attempt" => number)

# ===== the run =====

struct SampleItem
	item_id::String
	rank::Int
	anchor::Tuple{String, Int, Int}
	surface_sha256::String
end

function sample_items(sample_dir::AbstractString)::Vector{SampleItem}
	lines = readlines(joinpath(sample_dir, "membership.tsv"))
	column = Dict(
		name => index for (index, name) in enumerate(split(popfirst!(lines), '\t'))
	)
	return map(lines) do line
		fields = split(line, '\t')
		return SampleItem(
			fields[column["item_id"]],
			parse(Int, fields[column["rank"]]),
			(
				fields[column["file"]],
				parse(Int, fields[column["start_byte"]]),
				parse(Int, fields[column["end_byte"]]),
			),
			fields[column["surface_sha256"]],
		)
	end
end

model_tag(model::AbstractString) = replace(model, r"[^A-Za-z0-9._-]" => "_")

prompt_tag(prompt::Prompt) = replace(prompt.name, r"[^A-Za-z0-9._@-]" => "_")

function run_header(backend, arguments, manifest, prompt::Prompt)::Dict{String, Any}
	common = Dict{String, Any}(
		"sample_id" => manifest["sample_id"],
		"pass" => manifest["pass"],
		"pass_version" => manifest["pass_version"],
		"model" => arguments["model"],
		"prompt_name" => prompt.name,
		"prompt_path" => relpath(abspath(prompt.path), repository_root),
		"prompt_sha256" => prompt.sha256,
		"decision_procedure" => decision_procedure(backend, arguments, prompt),
		"answer_order" => arguments["answer-order"],
	)
	return merge(common, backend_settings(backend, arguments))
end

decision_procedure(backend, arguments, prompt::Prompt) =
	"$(backend_name(backend))/$(arguments["model"])/$(prompt.name)"

# what runs started before a setting was recorded used
const unrecorded_settings = Dict{String, Any}("answer_order" => "nodes-first")

function recorded_setting(existing, key)
	return get(existing, key, get(unrecorded_settings, key, nothing))
end

function check_settings_unchanged(run_dir, existing, header)
	changed = [
		key for key in keys(header) if recorded_setting(existing, key) != header[key]
	]
	isempty(changed) || error(
		"$(run_dir) was started with different settings ($(join(changed, ", "))); " *
		"use another --output",
	)
	return nothing
end

# a different model is a different method; anything else in the environment only warns
const refused_environment_changes = ("model_digest",)

function check_environment(run_dir, existing, environment)
	changed = [
		key for key in keys(environment)
		if haskey(existing, key) && existing[key] != environment[key]
	]
	refused = filter(in(refused_environment_changes), changed)
	isempty(refused) || error(
		"$(run_dir) was started with a different $(join(refused, " and ")); " *
		"use another --output",
	)
	for key in changed
		println(
			"warning: $(run_dir) was started with $(key) $(existing[key]), ",
			"now $(environment[key])",
		)
	end
	return nothing
end

function open_run!(
	run_dir::AbstractString, header::Dict{String, Any}, environment::Dict{String, Any}
)
	state = repository_state()
	mkpath(run_dir)
	path = joinpath(run_dir, "run.toml")
	if isfile(path)
		existing = TOML.parsefile(path)
		check_settings_unchanged(run_dir, existing, header)
		check_environment(run_dir, existing, environment)
	else
		open(path, "w") do io
			TOML.print(io, merge(header, environment, state, Dict(
				"started_utc" => string(now(UTC)),
				"julia_version" => string(VERSION),
			)); sorted = true)
		end
	end
	append_line(joinpath(run_dir, "starts.jsonl"), JSON.json(merge(
		environment, state, Dict("started_utc" => string(now(UTC))),
	)))
	return nothing
end

const not_attempted = ("transport_error",)

const skipped_statuses = ("missing_block", "ineligible", "surface_changed")

function priced_responses(responses_path::AbstractString)
	isfile(responses_path) || return Dict{String, Any}[]
	responses = JSON.parse.(filter(!isempty, readlines(responses_path)))
	return filter(response -> !isnothing(get(response, "cost_usd", nothing)), responses)
end

run_cost(responses_path) =
	sum(response -> response["cost_usd"], priced_responses(responses_path); init = 0.0)

function report_cost(responses_path::AbstractString)
	responses = priced_responses(responses_path)
	isempty(responses) && return nothing
	total = run_cost(responses_path)
	tokens(name) = sum(response -> response[name], responses)
	println(
		"\ncost \$$(round(total; digits = 2)) over $(length(responses)) answers, ",
		"\$$(round(total / length(responses); digits = 4)) each",
	)
	println(
		"tokens: $(tokens("prompt_tokens")) uncached input, ",
		"$(tokens("cache_write_tokens")) cache writes, ",
		"$(tokens("cache_read_tokens")) cache reads, ",
		"$(tokens("answer_tokens")) output including thinking",
	)
	return nothing
end

struct ItemProgress
	settled::Bool
	failures::Int
end

const no_progress = ItemProgress(false, 0)

settles(status::AbstractString) = status == "committed" || status in skipped_statuses

function progress_after(earlier::ItemProgress, status::AbstractString)::ItemProgress
	settles(status) && return ItemProgress(true, earlier.failures)
	return ItemProgress(earlier.settled, earlier.failures + 1)
end

function item_progress(run_dir::AbstractString)::Dict{String, ItemProgress}
	path = joinpath(run_dir, "responses.jsonl")
	progress = Dict{String, ItemProgress}()
	isfile(path) || return progress
	for line in eachline(path)
		isempty(strip(line)) && continue
		response = JSON.parse(line)
		response["status"] in not_attempted && continue
		item_id = response["item_id"]
		earlier = get(progress, item_id, no_progress)
		progress[item_id] = progress_after(earlier, response["status"])
	end
	return progress
end

attempts_allowed(arguments) = 1 + arguments["retries"]

finished(progress::ItemProgress, arguments) =
	progress.settled || progress.failures >= attempts_allowed(arguments)

function append_line(path::AbstractString, line::AbstractString)
	open(path, "a") do io
		println(io, line)
	end
	return nothing
end

function record_line(record::Adjudication.ExaminationRecord)::String
	buffer = IOBuffer()
	Adjudication.write_json(buffer, record)
	return String(take!(buffer))
end

struct Attempt
	status::String
	detail::String
	record::Union{Nothing, Adjudication.ExaminationRecord}
	reply::Union{Nothing, ModelReply}
end

function attempt(backend, arguments, prompt, harness, pass, item)::Attempt
	reply = try
		ask_model(backend, arguments, conversation(prompt, item))
	catch failure
		failure isa InterruptException && rethrow()
		return Attempt("transport_error", sprint(showerror, failure), nothing, nothing)
	end
	try
		answer = parse_answer(reply.content)
		record = Adjudication.commit!(
			harness, pass, item, decision(answer.outcome, answer, item.projection.text);
			decision_procedure = decision_procedure(backend, arguments, prompt),
		)
		return Attempt("committed", "", record, reply)
	catch failure
		failure isa UnusableAnswer && return Attempt(
			"unusable_answer", unusable_detail(failure, reply), nothing, reply,
		)
		failure isa UnlocatedText && return Attempt(
			"unlocated_text", "$(failure.label) $(repr(failure.text))", nothing, reply,
		)
		failure isa Adjudication.ReviewItem &&
			return Attempt(failure.category, failure.detail, nothing, reply)
		rethrow()
	end
end

function rule_attempt(rule, harness, pass, item)::Attempt
	record = Adjudication.commit!(
		harness, pass, item, Adjudication.Decision(:negative);
		decision_procedure = "rule/$(rule_name(rule))",
	)
	return Attempt("committed", "", record, nothing)
end

function unusable_detail(failure::UnusableAnswer, reply::ModelReply)::String
	reply.hit_token_limit || return failure.reason
	return "$(failure.reason); stopped at the token limit " *
		"($(reply.answer_tokens) tokens, $(length(reply.thinking)) characters of thinking)"
end

outcome_name(::Nothing) = nothing
outcome_name(record::Adjudication.ExaminationRecord) = String(record.outcome)

item_cost(::Nothing, reply) = nothing
item_cost(prices::Prices, ::Nothing) = nothing
item_cost(prices::Prices, reply::ModelReply) = reply_cost(prices, reply)

function response_line(
	sample_item::SampleItem, attempt::Attempt, seconds, cost, provenance,
)
	reply = attempt.reply
	return JSON.json(merge(provenance, Dict(
		"item_id" => sample_item.item_id,
		"rank" => sample_item.rank,
		"surface_sha256" => sample_item.surface_sha256,
		"status" => attempt.status,
		"outcome" => outcome_name(attempt.record),
		"detail" => attempt.detail,
		"seconds" => round(seconds; digits = 2),
		"prompt_tokens" => isnothing(reply) ? 0 : reply.prompt_tokens,
		"answer_tokens" => isnothing(reply) ? 0 : reply.answer_tokens,
		"cache_write_tokens" => isnothing(reply) ? 0 : reply.cache_write_tokens,
		"cache_read_tokens" => isnothing(reply) ? 0 : reply.cache_read_tokens,
		"cost_usd" => cost,
		"stop_reason" => isnothing(reply) ? nothing : reply.stop_reason,
		"content" => isnothing(reply) ? nothing : reply.content,
		"thinking" => isnothing(reply) ? nothing : reply.thinking,
	)))
end

function save!(
	records_path, responses_path, sample_item, attempt, seconds, cost, provenance,
)
	isnothing(attempt.record) || append_line(records_path, record_line(attempt.record))
	append_line(
		responses_path, response_line(sample_item, attempt, seconds, cost, provenance),
	)
	return nothing
end

function skipped_line(sample_item::SampleItem, status::AbstractString)
	return JSON.json(Dict(
		"item_id" => sample_item.item_id,
		"rank" => sample_item.rank,
		"surface_sha256" => sample_item.surface_sha256,
		"status" => status,
	))
end

spending_note(::Nothing) = ""
spending_note(spent::Float64) = "  \$$(round(spent; digits = 2)) spent"

function how_answered(provenance)::String
	haskey(provenance, "rule") && return "  by rule $(provenance["rule"])"
	provenance["attempt"] == 1 && return ""
	return "  attempt $(provenance["attempt"])"
end

function report_progress(
	sample_item, total, attempt, seconds, done, remaining, started, spent, provenance,
)
	elapsed_minutes = (time() - started) / 60
	rate = done / max(elapsed_minutes, 1e-9)
	label = something(outcome_name(attempt.record), attempt.status)
	println(
		"[$(sample_item.rank)/$(total)] $(sample_item.item_id)  $(rpad(label, 22))",
		"$(lpad(round(seconds; digits = 1), 6)) s  ",
		"$(round(rate; digits = 1)) items/min  ",
		"eta $(round(Int, remaining / rate)) min",
		spending_note(spent),
		how_answered(provenance),
	)
	isempty(attempt.detail) || println("    ", first(attempt.detail, 160))
	return nothing
end

eligible(harness, pass, block) = Adjudication.population_predicate(pass.population)(
	block.kind, get(harness.rubriques, block.source_id, nothing),
)

function main()
	arguments = settings()
	sample_dir = arguments["sample_dir"]
	manifest = TOML.parsefile(joinpath(sample_dir, "manifest.toml"))
	pass = Adjudication.pass_definition(manifest["pass"])
	isnothing(pass) && error("unknown adjudication pass: $(manifest["pass"])")
	pass.pass_version == manifest["pass_version"] ||
		error("sample was drawn under $(pass.pass) v$(manifest["pass_version"])")

	backend = get(backends, arguments["backend"], nothing)
	isnothing(backend) &&
		error("--backend must be one of $(join(sort(collect(keys(backends))), ", "))")
	arguments["endpoint"] = something(arguments["endpoint"], default_endpoint(backend))
	arguments["max-answer-tokens"] = something(
		arguments["max-answer-tokens"], default_answer_tokens(backend),
	)
	check_settings(backend, arguments)
	check_answer_order(arguments)
	prices = model_prices(backend, arguments["model"])
	prompt = read_prompt(arguments["prompt"])
	run_dir = something(
		arguments["output"],
		joinpath(
			sample_dir, "predictions",
			"$(prompt_tag(prompt))__$(model_tag(arguments["model"]))",
		),
	)
	open_run!(
		run_dir,
		run_header(backend, arguments, manifest, prompt),
		run_environment(backend, arguments),
	)
	records_path = joinpath(run_dir, "records.jsonl")
	responses_path = joinpath(run_dir, "responses.jsonl")

	println("loading corpus…")
	documents = Source.read_corpus(
		arguments["source_dir"]; patches_path = checked_patches(arguments["patches"]),
	)
	corpus = Census.census(documents)
	harness = Adjudication.Harness(documents, corpus, Adjudication.Store(mktempdir()))

	items = sample_items(sample_dir)
	progress = item_progress(run_dir)
	progress_of(sample_item) = get(progress, sample_item.item_id, no_progress)
	pending = filter(items) do sample_item
		return !finished(progress_of(sample_item), arguments)
	end
	arguments["limit"] > 0 && (pending = first(pending, arguments["limit"]))
	retrying = count(sample_item -> progress_of(sample_item).failures > 0, pending)
	println(
		"$(manifest["sample_id"]): $(length(items) - length(pending)) of ",
		"$(length(items)) done, running $(length(pending)), ",
		"$(retrying) of them after a failed attempt",
	)
	println("model $(arguments["model"]), prompt $(prompt.name)")
	println(
		"up to $(arguments["retries"]) further attempts after an authoring failure, ",
		"at temperature $(arguments["retry-temperature"])",
	)
	println("run: $(run_dir)\n")

	spent = isnothing(prices) ? nothing : run_cost(responses_path)
	started = time()
	for (done, sample_item) in enumerate(pending)
		block = get(harness.blocks, sample_item.anchor, nothing)
		if isnothing(block)
			println("[$(sample_item.rank)] $(sample_item.item_id): no block at anchor")
			append_line(responses_path, skipped_line(sample_item, "missing_block"))
			continue
		end
		if !eligible(harness, pass, block)
			println("[$(sample_item.rank)] $(sample_item.item_id): outside the population")
			append_line(responses_path, skipped_line(sample_item, "ineligible"))
			continue
		end
		item = Adjudication.adjudication_item(harness, block, sample_item.item_id)
		if Adjudication.surface_sha256(item) != sample_item.surface_sha256
			println("[$(sample_item.rank)] $(sample_item.item_id): surface changed")
			append_line(responses_path, skipped_line(sample_item, "surface_changed"))
			continue
		end

		rule = deciding_rule(RuleInput(item))
		if !isnothing(rule)
			result = rule_attempt(rule, harness, pass, item)
			provenance = Dict{String, Any}("rule" => rule_name(rule))
			save!(
				records_path, responses_path, sample_item,
				result, 0.0, nothing, provenance,
			)
			report_progress(
				sample_item, length(items), result, 0.0,
				done, length(pending) - done, started, spent, provenance,
			)
			continue
		end

		transport_failed = false
		first_number = progress_of(sample_item).failures + 1
		for number in first_number:attempts_allowed(arguments)
			this_attempt = attempt_arguments(backend, arguments, number)
			item_started = time()
			result = attempt(backend, this_attempt, prompt, harness, pass, item)
			seconds = time() - item_started
			if result.status in not_attempted
				println("stopping at $(sample_item.item_id): $(result.detail)")
				transport_failed = true
				break
			end
			cost = item_cost(prices, result.reply)
			isnothing(cost) || (spent += cost)
			provenance = attempt_provenance(backend, this_attempt, number)
			save!(
				records_path, responses_path, sample_item,
				result, seconds, cost, provenance,
			)
			report_progress(
				sample_item, length(items), result, seconds,
				done, length(pending) - done, started, spent, provenance,
			)
			result.status == "committed" && break
		end
		transport_failed && break
	end

	isnothing(prices) || report_cost(responses_path)
	println("\nrun: $(run_dir)")
	return nothing
end

main()
