#!/usr/bin/env raku
use v6.d;

use LLM::Resources;
use LLM::Functions;

#my $llm-evaluator = llm-configuration('ollama', model => 'ornith-1.5:9b');
my $llm-evaluator = llm-configuration('ollama', model => 'gpt-oss:20b');

my $spec = q:to/END/;
make a brand new recommender with the data @dsData;
apply LSI functions IDF, None, Cosine;
recommend by profile for passengerSex:male, and passengerClass:1st;
join across with @dsData on "id";
echo the pipeline value;
END

my $tStart = now;
my $res = llm-dsl-translation($spec, workflow-spec => 'SMRMon', lang => 'WL', method => 'nlp-template-engine', :$llm-evaluator);
my $tEnd = now;

say "Generated for {$tEnd - $tStart} seconds:";
say $res
