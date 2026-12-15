## Question Generation Prompt
#### The following prompts were used for Gemma to generate benchmark questions...
#

You are designing an evaluation dataset in order to compare locally hosted language models for a software engineering project. 


Project context:
The developer aims to deploy, troubleshoot, test and enhance an existing Python-based cybersecurity adviser (called Fortis).

You must generate 25 independent evaluation tasks:
- 7 tasks that assess Python coding and debugging
- 6 tasks that assess technical reasoning
- 5 tasks that assess cybersecurity analysis
- 4 tasks that assess factual reliability
- 3 tasks that assess instruction-following

Requirements:
1. Use self-contained examples.
2. Do not assume access to the actual code or Fortis repository.
3. Include a clear expected answer for every task.
4. For coding tasks, include executable Python unit tests.
5. For cybersecurity tasks, include a marking rubric with objectively verifiable criteria.
6. Include questions with deliberately insufficient information to test hallucination behaviour.
7. Include at least two tasks involving multiple related Python files.
8. Avoid subjective questions without marking criteria.
9. Do not use existing benchmark questions verbatim.
10. Keep task difficulty realistic for a final year undergraduate software engineer.
11. For coding tasks, specify any required function signatures, input/output behaviour, permitted dependencies and edge cases. Provide unit tests separately from the candidate prompt. This is so models can be tested uniformly.
12. clearly seperate model-facing prompts from the reference answer, unit tests, scoring etc.
13. Each question must be model-neutral without any in particular being favoured. Identities will be hidden during evaluation.
14. For coding tasks, provide executable pytest unit tests and specify expected Python filenames, function signatures and permitted imports. The candidate-facing prompt must contain all information necessary to implement the solution (but must not include the tests or reference solution).
15. Ensure each task can be evaluated independently. For coding tasks, include a machine-readable expected filename and unit tests. For other tasks, provide explicit marking criteria that can be scored against the reference answer.

For each task provide:

- A Unique ID (1-25)
- Its Category (What the task evaluates)
- Its Difficulty (1-5 where 5 is the highest)
- Prompt
- Reference answer
- Scoring criteria
- Maximum score
- Validation method

Return the dataset in structured JSON format without any additional text.

Do not invent references or claim that any generated questions have been independently validated.