import re
import sys
import time
from collections import Counter
from pathlib import Path

# Match words containing lowercase letters and optional apostrophes.
TOKEN_PATTERN = re.compile(r"[a-z]+(?:'[a-z]+)*")


def tokenize(text):
    # Convert text to lowercase and extract individual words.
    return TOKEN_PATTERN.findall(text.lower())


def main():
    # Check that the input path is provided.
    if len(sys.argv) != 2:
        print("Usage: python wordcount_baseline.py <input_path>")
        sys.exit(1)

    input_path = Path(sys.argv[1])

    # Identify input files from either a directory or a single file.
    if input_path.is_dir():
        input_files = sorted(input_path.glob("part-*.txt"))
    elif input_path.is_file():
        input_files = [input_path]
    else:
        print(f"Input path does not exist: {input_path}")
        sys.exit(1)

    # Stop if no valid input text files are found.
    if not input_files:
        print(f"No input text files found in: {input_path}")
        sys.exit(1)

    # Start measuring the word-count execution time.
    start_time = time.perf_counter()

    # Initialise a counter to store word frequencies.
    word_counts = Counter()

    # Read each input file line by line and count its words.
    for input_file in input_files:
        with input_file.open("r", encoding="utf-8") as file:
            for line in file:
                word_counts.update(tokenize(line))

    # Calculate the total number of tokens and distinct words.
    total_tokens = sum(word_counts.values())
    distinct_words = len(word_counts)

    # Retrieve the 20 most frequent words.
    # Sort alphabetically when two words have the same frequency.
    top_20 = sorted(
        word_counts.items(),
        key=lambda item: (-item[1], item[0])
    )[:20]

    # Stop measuring the word-count execution time.
    end_time = time.perf_counter()
    execution_time = end_time - start_time

    # Display the word-count results.
    print("\n===== Python Word Count Results =====")
    print(f"Dataset: {input_path}")
    print(f"Total tokens: {total_tokens}")
    print(f"Distinct words: {distinct_words}")

    # Display the 20 most frequent words and their frequencies.
    print("\nTop 20 words:")
    for word, frequency in top_20:
        print(f"{word}: {frequency}")

    # Display the total execution time.
    print(f"\nExecution time: {execution_time:.2f} seconds")


if __name__ == "__main__":
    main()

