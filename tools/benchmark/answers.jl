# ===== reading the answer =====

struct UnusableAnswer <: Exception
	reason::String
end

struct ProposedNode
	forms::Vector{String}
	gloss::String
end

struct Positive end
struct Negative end
struct Unresolved end

const outcome_kinds = Dict(
	"positive" => Positive(), "negative" => Negative(), "unresolved" => Unresolved(),
)

struct ProposedAnswer
	outcome::Union{Positive, Negative, Unresolved}
	nodes::Vector{ProposedNode}
end

function parse_answer(content::AbstractString)::ProposedAnswer
	parsed = try
		JSON.parse(content)
	catch
		throw(UnusableAnswer("not JSON"))
	end
	parsed isa AbstractDict || throw(UnusableAnswer("not a JSON object"))
	outcome = get(outcome_kinds, get(parsed, "outcome", nothing), nothing)
	isnothing(outcome) && throw(UnusableAnswer("no recognized outcome"))
	nodes = get(parsed, "nodes", [])
	nodes isa AbstractVector || throw(UnusableAnswer("nodes is not a list"))
	return ProposedAnswer(outcome, [proposed_node(node) for node in nodes])
end

function proposed_node(node)::ProposedNode
	node isa AbstractDict || throw(UnusableAnswer("a node is not a JSON object"))
	forms = get(node, "forms", nothing)
	forms isa AbstractVector && all(form -> form isa AbstractString, forms) ||
		throw(UnusableAnswer("a node's forms are not a list of strings"))
	gloss = something(get(node, "gloss", ""), "")
	gloss isa AbstractString || throw(UnusableAnswer("a node's gloss is not a string"))
	return ProposedNode(String.(forms), String(strip(gloss)))
end

# ===== locating the answer in the target =====

struct UnlocatedText <: Exception
	label::String
	text::String
end

struct FoldedText
	text::String
	origins::Dict{Int, Int}
end

fold(character::Char) = character in ('’', '‘') ? '\'' : lowercase(character)

function folded(text::AbstractString)::FoldedText
	buffer = IOBuffer()
	origins = Dict{Int, Int}()
	for index in eachindex(text)
		isspace(text[index]) && continue
		origins[position(buffer) + 1] = index
		print(buffer, fold(text[index]))
	end
	return FoldedText(String(take!(buffer)), origins)
end

function occurrences(target::AbstractString, fragment::AbstractString)
	exact = findall(fragment, target)
	isempty(exact) || return exact
	folded_target = folded(target)
	folded_fragment = folded(fragment).text
	isempty(folded_fragment) && return UnitRange{Int}[]
	return [
		folded_target.origins[first(found)]:folded_target.origins[last(found)]
		for found in findall(folded_fragment, folded_target.text)
	]
end

function token_extent(target::AbstractString, found::UnitRange{Int})::UnitRange{Int}
	start = first(found)
	while start > 1 && !isspace(target[prevind(target, start)])
		start = prevind(target, start)
	end
	stop = last(found)
	while nextind(target, stop) <= ncodeunits(target) &&
			!isspace(target[nextind(target, stop)])
		stop = nextind(target, stop)
	end
	while stop > start && (target[stop] in (',', ';', ':') || isspace(target[stop]))
		stop = prevind(target, stop)
	end
	return start:stop
end

projected(target::AbstractString, found::UnitRange{Int}) =
	ProjectedSpan(first(found), nextind(target, last(found)))

function locate(
	target::AbstractString,
	fragment::AbstractString,
	label::AbstractString,
	cursor::Int,
)::ProjectedSpan
	candidates = occurrences(target, strip(fragment))
	isempty(candidates) && throw(UnlocatedText(label, fragment))
	after_cursor = findfirst(found -> first(found) >= cursor, candidates)
	chosen = candidates[something(after_cursor, 1)]
	return projected(target, token_extent(target, chosen))
end

struct LocatedNode
	span::ProjectedSpan
	forms::Vector{ProjectedSpan}
	gloss::Union{Nothing, ProjectedSpan}
end

function located_nodes(target::AbstractString, nodes::Vector{ProposedNode})
	cursor = 1
	located = LocatedNode[]
	for node in nodes
		forms = ProjectedSpan[]
		for form in node.forms
			span = locate(target, form, "form", cursor)
			push!(forms, span)
			cursor = span.end_byte
		end
		gloss = nothing
		if !isempty(node.gloss)
			gloss = locate(target, node.gloss, "gloss", cursor)
			cursor = gloss.end_byte
		end
		parts = isnothing(gloss) ? forms : vcat(forms, gloss)
		isempty(parts) && continue
		span = ProjectedSpan(
			minimum(part -> part.start_byte, parts),
			maximum(part -> part.end_byte, parts),
		)
		in_source_order = sort(forms; by = form -> form.start_byte)
		push!(located, LocatedNode(span, in_source_order, gloss))
	end
	return located
end

decision(::Negative, answer, target) = Adjudication.Decision(:negative)
decision(::Unresolved, answer, target) = Adjudication.Decision(:unresolved)

function decision(::Positive, answer::ProposedAnswer, target::AbstractString)
	nodes = located_nodes(target, answer.nodes)
	return Adjudication.Decision(
		:positive;
		exhaustive = true,
		selections = [
			Adjudication.FormSelection(node.span, node.forms, node.gloss)
			for node in nodes
		],
		residuals = Adjudication.residual_spans(target, [node.span for node in nodes]),
	)
end

# ===== committing the answer =====

struct CommitResult
	status::String
	detail::String
	record::Union{Nothing, Adjudication.ExaminationRecord}
end

CommitResult(failure::UnusableAnswer) =
	CommitResult("unusable_answer", failure.reason, nothing)

CommitResult(failure::UnlocatedText) =
	CommitResult("unlocated_text", "$(failure.label) $(repr(failure.text))", nothing)

CommitResult(failure::Adjudication.ReviewItem) =
	CommitResult(failure.category, failure.detail, nothing)

const AnswerFailure = Union{UnusableAnswer, UnlocatedText, Adjudication.ReviewItem}

function committed_answer(
	harness, pass, item, content::AbstractString; decision_procedure::AbstractString
)::CommitResult
	try
		answer = parse_answer(content)
		record = Adjudication.commit!(
			harness, pass, item, decision(answer.outcome, answer, item.projection.text);
			decision_procedure,
		)
		return CommitResult("committed", "", record)
	catch failure
		failure isa AnswerFailure || rethrow()
		return CommitResult(failure)
	end
end
