import json
import os
import time
import argparse
import requests
from datetime import datetime
from pathlib import Path

def load_json(filepath):
    with open(filepath, 'r', encoding='utf-8') as f:
        return json.load(f)

def save_result(result, folder, model_name):
    # Save each model's results in a separate file within the timestamped directory
    model_folder = Path(folder) / model_name.replace(":", "_")
    model_folder.mkdir(parents=True, exist_ok=True)

    filename = model_folder / f"task_{result['id']}.json"
    with open(filename, 'w', encoding='utf-8') as f:
        json.dump(result, f, indent=4)

def get_completed_tasks(folder, model_name):
    """Checks the output directory to see which tasks are already finished for a model."""
    model_folder = Path(folder) / model_name.replace(":", "_")
    if not model_folder.exists():
        return set()

    completed = set()
    for file in model_folder.glob("task_*.json"):
        try:
            # Extract ID from filename 'task_1.json' -> 1
            task_id = int(file.stem.split('_')[1])
            completed.add(task_id)
        except (ValueError, IndexError):
            continue
    return completed

def run_inference(model, prompt, config):
    payload = {
        "model": model,
        "prompt": prompt,
        "system": config["system_prompt"],
        "options": {
            "temperature": config["temperature"],
            "num_predict": config["num_predict"]
        },
        "stream": False
    }

    start_time = time.time()
    try:
        response = requests.post(config["ollama_url"], json=payload, timeout=360)
        response.raise_for_status()
        end_time = time.time()

        data = response.json()

        # Ollama returns duration in nanoseconds
        # eval_count is the number of tokens generated
        eval_count = data.get("eval_count", 0)
        eval_duration = data.get("eval_duration", 1)
        tokens_per_sec = eval_count / (eval_duration / 1e9) if eval_duration > 0 else 0

        return {
            "response": data.get("response", ""),
            "duration_seconds": end_time - start_time,
            "tokens_per_second": tokens_per_sec,
            "metrics": {
                "total_duration": data.get("total_duration"),
                "load_duration": data.get("load_duration"),
                "prompt_eval_count": data.get("prompt_eval_count"),
                "eval_count": data.get("eval_count"),
                "eval_duration": data.get("eval_duration")
            }
        }
    except requests.exceptions.RequestException as e:
        print(f"API Error for model {model}: {e}")
        return None

def main():
    parser = argparse.ArgumentParser(description="Local LLM Benchmark Suite")
    parser.add_argument("--smoke", action="store_true", help="Run smoke test (1 model, 2 questions)")
    parser.add_argument("--resume", type=str, help="Resume an existing evaluation directory")
    args = parser.parse_args()

    # 1. Load configurations and dataset
    config = load_json("config.json")
    dataset = load_json("questions.json")

    # Create a unique output directory for this run to avoid overwriting
    if args.resume:
        run_dir = args.resume

        if not os.path.isdir(run_dir):
            parser.error(f"Run directory does not exist: {run_dir}")
    else:
        timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        run_dir = os.path.join(config["output_dir"], f"run_{timestamp}")
        os.makedirs(run_dir, exist_ok=True)

        models = config["models"]
        questions = dataset

    models = config["models"]
    questions = dataset
    
    if args.smoke:
        print("--- RUNNING SMOKE TEST ---")
        models = models[:1]
        questions = questions[:2]

    print(f"Starting evaluation. Results saving to: {run_dir}")

    for model in models:
        print(f"\nEvaluating Model: {model}")

        # 6. Handle resumption
        completed = get_completed_tasks(run_dir, model)

        for task in questions:
            task_id = task["id"]
            if task_id in completed:
                print(f" Skipping Task {task_id} (already completed)")
                continue

            print(f" Processing Task {task_id} [{task['category']}]...", end=" ", flush=True)

            # 2. Send only the candidate-facing prompt
            result_data = run_inference(model, task["prompt"], config)

            if result_data:
                # 4. Save response immediately
                final_output = {
                    "id": task_id,
                    "model": model,
                    "category": task["category"],
                    "prompt": task["prompt"],
                    "response": result_data["response"],
                    "time_taken": result_data["duration_seconds"],
                    "tokens_per_sec": result_data["tokens_per_second"],
                    "metrics": result_data["metrics"]
                }
                save_result(final_output, run_dir, model)
                print("Done.")
            else:
                print("Failed.")

    print(f"\nEvaluation complete. All results are stored in {run_dir}")

if __name__ == "__main__":
    main()