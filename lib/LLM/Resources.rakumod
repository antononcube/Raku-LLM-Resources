use v6.d;

#==========================================================
# Export
#==========================================================

sub EXPORT {
    use LLM::Resources::DSLTranslation;
    Map.new:
            '&llm-dsl-translation' => &LLM::Resources::DSLTranslation::llm-dsl-translation
}

unit module LLM::Resources;

use LLM::Resources::Graphs;
use LLM::Resources::AgentSkillValidator;
use LLM::Graph;
use LLM::Functions;
use LLM::Prompts;
use Data::Importers;

#==========================================================
# LLM resource function
#==========================================================

#| LLM resource function for a given resource identifier.
proto sub llm-resource-function($resource, *%args) is export {*}

multi sub llm-resource-function(IO::Path:D $resource, *%args) {
    die "Cannot ingest the resource: $resource." unless $resource.f;
    my $text = slurp($resource);
    return llm-function({$text ~ "\n$_"}, |%args);
}

multi sub llm-resource-function(Str:D $resource, *%args) {
    # For $resource:

    # - Check is it a known prompt
    if llm-prompt-data{$resource} {
        my $prompt = llm-prompt($resource);
        return $prompt ~~ Callable:D ?? llm-function( { $prompt($_) }, |%args) !! llm-function({$prompt ~ "\n$_"}, |%args)
    }

    # - File location of a string -- to be used as prompt
    return llm-resource-function($resource.IO, |%args) if $resource.IO.f;

    # - Check is it a known graph
    if %LLM::Resources::Graphs::rules{$resource}:exists {
        my %rules = %LLM::Resources::Graphs::rules{$resource};

        my $llm-graph = llm-graph(%rules, |%args);

        # This should be a function; just a graph for now. (LLM::Graph objects are callables.)
        return $llm-graph;
    }

    # - URL location of a string -- to be used as prompt
    my $text;
    try {
        $text = data-import($resource, 'plaintext');
    }

    if !$! {
        return llm-function({$text ~ "\n$_"}, |%args);
    }

    # - At this point it is "just" a string
    return llm-function({$resource ~ "\n$_"}, |%args);
}

#==========================================================
# LLM resource graph
#==========================================================

#| Invoke a resource graph by its name with given input and operating values.
proto sub llm-resource-graph(|) is export {*}

multi sub llm-resource-graph(Str:D $graph-name, *%args) {
    return llm-resource-graph(:$graph-name, |%args);
}

multi sub llm-resource-graph(
        Str:D :graph(:name(:$graph-name))!,
        :%input!,
        :e(:$llm-evaluator) is copy = Whatever,
        Bool:D :$async = True,
        Bool:D :echo(:progress(:$progress-reporting)) = False
        ) {

    die 'Unknown graph name.'
    unless %LLM::Resources::Graphs::rules{$graph-name}:exists;

    my %rules = %LLM::Resources::Graphs::rules{$graph-name};

    $llm-evaluator = llm-evaluator($llm-evaluator);

    # Set the default evaluator to be user-specified one
    my $llm-evaluator-current = LLM::Resources::Graphs::get-default-llm-evaluator();
    LLM::Resources::Graphs::set-default-llm-evaluator($llm-evaluator);

    my $llm-graph = llm-graph(%rules, :$llm-evaluator, :$async, :$progress-reporting);

    $llm-graph.eval(%input);

    # Restore the default evaluator
    LLM::Resources::Graphs::set-default-llm-evaluator($llm-evaluator-current);

    # Maybe just result nodes? Or take return type argument.
    return $llm-graph;
}

#==========================================================
# Agent skill validation
#==========================================================

#| Verify is a given directory a valid agent skill.
sub is-valid-agent-skill($dir) is export {
    return LLM::Resources::AgentSkillValidator.new.is-valid($dir);
}

#==========================================================
# Prompt for available agent skills
#==========================================================

my $skills-prompt-preamble = q:to/END/;
Below are skills, each offering task-specific instructions. If the current task aligns with a skill's description,
use the 'activate-skill' tool with that skill's name to load its complete instructions.
END

#| Create skills prompt
proto sub skills-prompt($dir-spec, :$format = 'XML', :$preamble = Whatever, Bool:D :p(:$pairs) = False) is export {*}

multi sub skills-prompt($dir is copy = Whatever, :$format = 'XML', :$preamble = Whatever, Bool:D :p(:$pairs) = False) {

    if $dir.isa(Whatever) {
        $dir = %*ENV<DEFAULT_AI_SKILLS_DIR> // $*HOME.add(<.codex skills>);
        $dir = $*HOME.add(<.claude skills>) unless $dir.d;
        return '' unless $dir.d;
        return skills-prompt(dir($dir), :$format, :$preamble, :$pairs)
    }

    return '' without $dir;

    return skills-prompt([$dir, ], :$format, :$preamble, :$pairs)
}

multi sub skills-prompt(@dirs, :$format is copy = 'XML', :$preamble is copy = Whatever, Bool:D :p(:$pairs) = False) {

    if $format.isa(Whatever) { $format = 'json' }
    die 'The argument $format is exected to be one of "json", "xml", or Whatever.'
    unless $format ~~ Str:D && $format.lc ∈ <json xml>;

    if $preamble.isa(Whatever) { $preamble = $skills-prompt-preamble }
    die 'The argument $preamble is exected to be a string or Whatever.'
    unless $preamble ~~ Str:D;

    my @skill-dirs = @dirs.grep(*.&is-valid-agent-skill);

    die 'None of the specified directories is a skill directory.'
    unless @skill-dirs.elems > 0;

    # Not issuing the message because the Whatever dir spec my give skills directory with system subdirectories.
    #warn 'Some of the specified directories are not skill directories.'
    #unless @skill-dirs.elems == @dirs.elems;

    my @skill-shorts = @skill-dirs.map({ LLM::Resources::AgentSkillValidator.parse-frontmatter($_) });
    my $prompt;
    if $format.lc eq 'json' {
        $prompt = to-json({ skills => @skill-shorts });
    } elsif $format.lc eq 'xml' {
        $prompt = @skill-shorts.map({ "<skill>\n\t<name>{$_<name>}</name>\n\t<description>{$_<description>}</description>\n</skill>" }).join("\n")
    }

    $prompt = "$preamble\n\n$prompt";

    if $pairs {
        my %skill-files = @skill-dirs.grep(*.&is-valid-agent-skill).map({ LLM::Resources::AgentSkillValidator.parse-frontmatter($_)<name> => $_ });
        return {:$prompt, :%skill-files}
    }
    return $prompt
}

#==========================================================
# Skills configration arguments
#==========================================================

sub skills-configuration-arguments(
        $dir,                          #| Skill directories spec.
        :$format is copy = 'XML',      #| Format of skills list in the generated prompt.
        :$preamble is copy = Whatever, #| Preamble of the generated prompt.
        -->Map:D) is export {

    my %res = skills-prompt($dir, :$format, :$preamble, :pairs);

    #| Reads the full skill content from file name
    sub activate-skill(
            Str:D $skill-name #= skill name
                       ) {
        LLM::Resources::AgentSkillValidator.parse-skill-file(%res<skill-files>{$skill-name.lc})<body>
    }

    my $tool = LLM::Tool.new(&activate-skill);

    return {prompt => %res<prompt>, :$tool}
}

#==========================================================
# Extend &llm-configuration
#==========================================================

# It would have been nice to just attache to the proto of &lm-configuration in "LLM::Functions"
# another definition using multi sub, i.e. with :
#   multi sub llm-configuration($spec, :$skills!, *%args) {...}
# But instead an explicit attachment is done of similarly named sub.

#| LLM-configuration with skills -- it is attached to &llm-configuration.
#| (I.e. no need to use it by itself.)
sub llm-configuration-with-skills($spec, :$skills!, *%args) is export {
    my %res = skills-configuration-arguments($skills);
    if %res<prompt> {
        my @prompts = [|(%args<prompts> // []), %res<prompt>];
        my @tools = [|(%args<tools> // []), %res<tool>];
        my %args2 = %args.grep(*.key ∉ <prompts tools skills>);
        return llm-configuration($spec, :@prompts, :@tools, |%args2)
    }
    return llm-configuration($spec, |%args)
}

# Attach to &llm-configuration
LLM::Functions::EXPORT::DEFAULT::<&llm-configuration>.add_dispatchee(&llm-configuration-with-skills);