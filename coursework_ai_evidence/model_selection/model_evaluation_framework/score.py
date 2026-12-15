import json
import os
import requests
import csv
import re
import argparse
from pathlib import Path
from datetime import datetime

def load_json(filepath):
    with open(filepath, 'r', encoding='utf-8') as f:
        return json.load(f)

def extract_json(text):
    """Extracts JSON content from potential markdown blocks."""
    match = re.search(r'(\{.*})', text, re.DOTALL)
    if match:
        return match.group(1)
    return text

def get_judge_score(model_name, task_data, candidate_response, config):
    prompt = (
        f"Task ID: {task_data['id']}\n"
        f"Category: {task_data['category']}\n"
        f"Question: {task_data['prompt']}\n"
        f"Reference Answer: {task_data['reference_answer']}\n"
        f"Scoring Criteria: {task_data['scoring_criteria']}\n"
        f"Maximum Score: {task_data['max_score']}\n\n"
        f"Candidate Response:\n{candidate_response}\n\n"
        f"Score the response based on the criteria. Return a JSON object with exactly these keys: "
        f"\"id\", \"score\", \"max_score\", \"justification\", \"factual_errors\", \"unsupported_claims\"."
    )

    payload = {
        "model": config["judge_model"],
        "prompt": prompt,
        "system": config["judge_system_prompt"],
        "options": {"temperature": 0.1},
        "stream": False,
        "format": "json"
    }

    try:
        response = requests.post(config["ollama_url"], json=payload, timeout=180)
        response.raise_for_status()
        raw_content = response.json().get("response", "")
        json_content = extract_json(raw_content)
        data = json.loads(json_content)

        # Validation: Ensure score is a number and within bounds
        required = {
            "id",
            "score",
            "max_score",
            "justification",
            "factual_errors",
            "unsupported_claims"
        }

        if not required.issubset(data):
            print("Judge response missing required fields.")
            return None

        try:
            score = float(data["score"])
            max_score = float(data["max_score"])

            if (
                data["id"] != task_data["id"]
                or max_score != float(task_data["max_score"])
                or not 0 <= score <= max_score
            ):
                print("Judge returned an invalid ID or score.")
                return None

        except (TypeError, ValueError):
            print("Judge returned invalid score values.")
            return None

        return data

    except (requests.exceptions.RequestException, json.JSONDecodeError, ValueError) as e:
        print(f"Judge Error for Task {task_data['id']}: {e}")
        return None

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--run",
        required=True,
        help="Path to the evaluation run to score"
    )
    args = parser.parse_args()

    config = load_json("config.json")
    dataset = load_json("questions.json")

    # Setup scoring directory
    score_root = Path("scores")
    score_root.mkdir(exist_ok=True)

    # Find all run directories in eval_results
    run_dir = Path(args.run)

    if not run_dir.is_dir():
        parser.error(f"Evaluation directory not found: {run_dir}")

    run_dirs = [run_dir]

    for run_dir in run_dirs:
        print(f"Processing run: {run_dir.name}")
        run_score_dir = score_root / run_dir.name
        run_score_dir.mkdir(exist_ok=True)

        # Iterate through models in this run
        for model_dir in run_dir.iterdir():
            if not model_dir.is_dir(): continue
            model_name = model_dir.name
            model_score_dir = run_score_dir / model_name
            model_score_dir.mkdir(exist_ok=True)

            for task_file in model_dir.glob("task_*.json"):
                # Load candidate response
                res_data = load_json(task_file)
                task_id = res_data["id"]

                # Find corresponding question data
                task_info = next((q for q in dataset if q["id"] == task_id), None)
                if not task_info: continue

                # Requirement: Only score non-coding questions
                if task_info["category"] == "Python coding and debugging":
                    continue

                # Resume interrupted scoring
                score_file = model_score_dir / f"task_{task_id}_score.json"
                if score_file.exists():
                    continue

                print(f" Judging {model_name} | Task {task_id}...", end=" ", flush=True)
                score_result = get_judge_score(model_name, task_info, res_data["response"], config)

                if score_result:
                    with open(score_file, 'w', encoding='utf-8') as f:
                        json.dump(score_result, f, indent=4)
                    print("Done.")
                else:
                    print("Failed.")

    # --- Export Phase ---
    export_results(run_dirs, dataset, config)

def export_results(run_dirs, dataset, config):
    all_metrics = []

    for run_dir in run_dirs:
        # We only export the most recent run for the CSV summary
        # To export all, move this logic outside the loop or change logic
        pass

    # For simplicity, we'll process the absolute latest run directory
    latest_run = sorted(run_dirs)[-1] if run_dirs else None
    if not latest_run:
        print("No runs found to export.")
        return

    score_root = Path("scores") / latest_run.name

    for model_dir in latest_run.iterdir():
        if not model_dir.is_dir(): continue
        model_name = model_dir.name

        for task in dataset:
            t_id = task["id"]
            cat = task["category"]

            # Get candidate response metadata
            resp_path = latest_run / model_name / f"task_{t_id}.json"
            # Get judge score
            score_path = score_root / model_name / f"task_{t_id}_score.json"

            score_val = "NOT EVALUATED"
            max_score = task["max_score"]
            pct = "NOT EVALUATED"
            resp_time = "N/A"
            tps = "N/A"

            if resp_path.exists():
                res_data = load_json(resp_path)
                resp_time = res_data.get("time_taken", "N/A")
                tps = res_data.get("tokens_per_sec", "N/A")

                if score_path.exists():
                    s_data = load_json(score_path)
                    score_val = s_data.get("score")
                    pct = (float(score_val) / float(max_score)) * 100

            all_metrics.append({
                "Model": model_name,
                "Question ID": t_id,
                "Category": cat,
                "Score": score_val,
                "Max Score": max_score,
                "Percentage": pct,
                "Response Time": resp_time,
                "TPS": tps
            })



    # Write results.csv
    with open("results.csv", "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=all_metrics[0].keys())
        writer.writeheader()
        writer.writerows(all_metrics)

    # Write summary.csv (Averages)
    summaries = []
    unique_models = sorted(list(set(m["Model"] for m in all_metrics)))
    unique_cats = sorted(list(set(m["Category"] for m in all_metrics)))

    for m in unique_models:
        m_scores = [float(x["Percentage"]) for x in all_metrics if x["Model"] == m and x["Percentage"] != "NOT EVALUATED"]
        avg = sum(m_scores)/len(m_scores) if m_scores else "N/A"
        summaries.append({"Entity": m, "Type": "Model", "Avg Percentage": avg})

    for model in unique_models:
        for category in unique_cats:
            category_scores = [
                float(row["Percentage"])
                for row in all_metrics
                if row["Model"] == model
                and row["Category"] == category
                and row["Percentage"] != "NOT EVALUATED"
            ]

            average = (
                sum(category_scores) / len(category_scores)
                if category_scores else "N/A"
            )

            summaries.append({
                "Entity": model,
                "Type": f"Category: {category}",
                "Avg Percentage": average
            })

    with open("summary.csv", "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=["Entity", "Type", "Avg Percentage"])
        writer.writeheader()
        writer.writerows(summaries)

    print(f"Exports completed: results.csv and summary.csv based on {latest_run.name}")

if __name__ == "__main__":
    main()
