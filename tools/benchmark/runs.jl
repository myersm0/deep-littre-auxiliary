# ===== the items of a sample =====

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

struct Unavailable
	status::String
end

eligible(harness, pass, block) = Adjudication.population_predicate(pass.population)(
	block.kind, get(harness.rubriques, block.source_id, nothing),
)

function sampled_item(harness, pass, sample_item::SampleItem)
	block = get(harness.blocks, sample_item.anchor, nothing)
	isnothing(block) && return Unavailable("missing_block")
	eligible(harness, pass, block) || return Unavailable("ineligible")
	item = Adjudication.adjudication_item(harness, block, sample_item.item_id)
	Adjudication.surface_sha256(item) == sample_item.surface_sha256 ||
		return Unavailable("surface_changed")
	return item
end

function committed_rule(harness, pass, item, rule)::Adjudication.ExaminationRecord
	return Adjudication.commit!(
		harness, pass, item, Adjudication.Decision(:negative);
		decision_procedure = "rule/$(rule_name(rule))",
	)
end

# ===== the lines of a run directory =====

const not_attempted = ("transport_error",)

const skipped_statuses = ("missing_block", "ineligible", "surface_changed")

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

outcome_name(::Nothing) = nothing
outcome_name(record::Adjudication.ExaminationRecord) = String(record.outcome)

function skipped_line(sample_item::SampleItem, status::AbstractString)
	return JSON.json(Dict(
		"item_id" => sample_item.item_id,
		"rank" => sample_item.rank,
		"surface_sha256" => sample_item.surface_sha256,
		"status" => status,
	))
end
