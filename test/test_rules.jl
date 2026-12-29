@testset "answering by rule" begin
	decided(target; headword = "NOËL", rubrique = supplement, label_spans = UnitRange{Int}[]) =
		deciding_rule(RuleInput(headword, rubrique, target, label_spans))

	@test decided("NOËL.") isa HeadingOnlySupplement
	@test decided("NOËL. Ajoutez :") isa HeadingOnlySupplement
	@test isnothing(decided("NOËL. Ajoutez : Bûche de Noël, gâteau."))
	@test isnothing(decided("NOËL."; rubrique = nothing))

	@test decided("NOËL. Ajoutez : - ÉTYM. Lat. natalis.") isa SupplementEtymology
	@test decided("NOËL. - ÉTYM. Ajoutez : Lat. natalis.") isa SupplementEtymology
	@test isnothing(decided("NOËL. Ajoutez : - ÉTYM. Lat. natalis. - REM. On dit la Noël."))

	@test decided("Fig."; rubrique = nothing, label_spans = [1:4]) isa LabelsOnly
	@test decided(""; rubrique = nothing) isa LabelsOnly
	@test isnothing(decided("Fig. Mourir."; rubrique = nothing, label_spans = [1:4]))
end
