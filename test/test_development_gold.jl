const development_samples = (
	"decomposition_development_002",
	"decomposition_development_004",
	"decomposition_development_005",
)

constituent_spans(assertion, name) =
	[part.span for part in assertion.constituents if part.name == name]

quoted(target, spans) = [String(slice(target, span)) for span in spans]

function as_proposed(target, assertion)::ProposedNode
	return ProposedNode(
		quoted(target, constituent_spans(assertion, "form")),
		join(quoted(target, constituent_spans(assertion, "gloss"))),
	)
end

gloss_spans(node::LocatedNode) = isnothing(node.gloss) ? ProjectedSpan[] : [node.gloss]

function relocated(target, assertions)
	return [
		(node.forms, gloss_spans(node))
		for node in located_nodes(
			target, [as_proposed(target, assertion) for assertion in assertions],
		)
	]
end

recorded(assertions) = [
	(constituent_spans(assertion, "form"), constituent_spans(assertion, "gloss"))
	for assertion in assertions
]

@testset "development gold, quoted back as an answer, is located where it was marked" begin
	for sample_id in development_samples
		sample_dir = joinpath(repository_root, "benchmark", "samples", sample_id)
		manifest = TOML.parsefile(joinpath(sample_dir, "manifest.toml"))
		targets = read_targets(sample_dir)
		records = read_records(gold_location(nothing, manifest))
		positives = [
			(targets[member.item_id], records[record_key(member)].assertions)
			for member in read_members(sample_dir)
			if haskey(records, record_key(member)) &&
				records[record_key(member)].outcome == :positive
		]
		@test !isempty(positives)
		for (target, assertions) in positives
			@test relocated(target, assertions) == recorded(assertions)
		end
	end
end
