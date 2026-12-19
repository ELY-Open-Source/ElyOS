"""Usage: ely-finetune <Hugging Face directory> <cases.jsonl> <adapter.gguf>

Trains a LoRA adapter of the model in the directory on the cases, each a JSON object with "prompt" and "reply",
learning each reply after its prompt in the tokenizer's chat template, and writes it as an f16 GGUF adapter.
"""

import json
import logging
import os
import subprocess
import sys

import torch
from peft import LoraConfig, get_peft_model
from transformers import AutoModelForCausalLM, AutoTokenizer

RANK = 8
ALPHA = 16
DROPOUT = 0.05
EPOCHS = 2
LEARNING_RATE = 2e-4
MAX_TOKENS = 512
SEED = 0

log = logging.getLogger("ely-finetune")


def examples(tokenizer, path):
    with open(path, encoding="utf-8") as cases:
        for line in cases:
            case = json.loads(line)
            asked = [{"role": "user", "content": case["prompt"]}]
            prompt = tokenizer.apply_chat_template(asked, add_generation_prompt=True, tokenize=True, return_dict=False)
            whole = tokenizer.apply_chat_template(asked + [{"role": "assistant", "content": case["reply"]}], tokenize=True, return_dict=False)
            ids = torch.tensor([whole[:MAX_TOKENS]])
            labels = ids.clone()
            labels[0, :len(prompt)] = -100
            yield ids, labels


def main(base, data, output):
    torch.manual_seed(SEED)
    tokenizer = AutoTokenizer.from_pretrained(base)
    model = AutoModelForCausalLM.from_pretrained(base, dtype=torch.float32)
    model = get_peft_model(model, LoraConfig(r=RANK, lora_alpha=ALPHA, lora_dropout=DROPOUT, target_modules="all-linear", task_type="CAUSAL_LM"))
    batches = list(examples(tokenizer, data))
    optimizer = torch.optim.AdamW([p for p in model.parameters() if p.requires_grad], lr=LEARNING_RATE)
    model.train()
    for epoch in range(EPOCHS):
        total = 0.0
        for ids, labels in batches:
            loss = model(input_ids=ids, labels=labels).loss
            loss.backward()
            optimizer.step()
            optimizer.zero_grad()
            total += loss.item()
        log.info("epoch %d of %d: mean loss %.4f over %d cases", epoch + 1, EPOCHS, total / len(batches), len(batches))
    adapter = os.path.join(os.path.dirname(output), "adapter")
    model.save_pretrained(adapter)
    subprocess.run([sys.executable, "@convert@", "--base", base, "--outtype", "f16", "--outfile", output, adapter], check=True)
    log.info("wrote %s", output)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(name)s: %(message)s")
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
