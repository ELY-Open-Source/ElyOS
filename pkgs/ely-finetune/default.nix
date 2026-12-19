# ely-finetune (TASKS.md D68 (5)): trains a LoRA adapter of the chat model on CPU and converts it with the source of `llama-cpp`, the inference service's.
{
  writers,
  python3Packages,
  llama-cpp,
}:
writers.writePython3Bin "ely-finetune"
  {
    libraries = with python3Packages; [
      numpy
      peft
      pyyaml
      safetensors
      sentencepiece
      torch
      transformers
    ];
    flakeIgnore = [ "E501" ];
  }
  (
    builtins.replaceStrings [ "@convert@" ] [ "${llama-cpp.src}/convert_lora_to_gguf.py" ] (
      builtins.readFile ./ely-finetune.py
    )
  )
