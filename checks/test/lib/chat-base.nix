# The Hugging Face directory the test chat model of models.nix was converted from (ely.ai.models.chat.base), for tests that train a LoRA adapter (TASKS.md D68 (4)).
{ pkgs }:
let
  revision = "12fd25f77366fa6b3b4b768ec3050bf629380bac";
  file = name: hash: {
    inherit name;
    path = pkgs.fetchurl {
      url = "https://huggingface.co/HuggingFaceTB/SmolLM2-135M-Instruct/resolve/${revision}/${name}";
      inherit hash;
    };
  };
in
pkgs.linkFarm "SmolLM2-135M-Instruct" [
  (file "config.json" "sha256-jrdA6Lvkz/lep7RYjReiQy3rFugHW8WCj/e6m+lNmCo=")
  (file "generation_config.json" "sha256-h7kW7aqrZrOJm50N0HUnJ9/2ZmaG2gUE2JrgpuBVoBM=")
  (file "model.safetensors" "sha256-WvVxy/B05tIaA1KNIzB5LlMspgjySscKFD9rNploq4w=")
  (file "special_tokens_map.json" "sha256-K3N5866BNSkoGlxgK8WhHB1OCpkQeqpZf+k2wegTylI=")
  (file "tokenizer.json" "sha256-nKms3bZSWhlOyKx6h/JPu6cjKpoV/6GvDBIk/NiI5Hw=")
  (file "tokenizer_config.json" "sha256-Tsd9RPYu/rONfgRKHbMY9qk5Q4QlMS36MzuDgtutmN8=")
]
