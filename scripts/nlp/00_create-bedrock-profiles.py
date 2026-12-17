"""Create the tagged Bedrock inference profiles that charge model calls to this project.

Bedrock cannot tag a single call. It bills by inference profile, so each model gets a
copy that carries the project code, and `02_code-text.py` only calls those copies.
Names and tag keys follow the other Urban profiles in the account. Run once per model;
a profile that already exists is left alone.

  python scripts/nlp/00_create-bedrock-profiles.py
"""

import boto3

REGION = "us-east-1"
PROJECT_CODE = "103682-0001-001-00001-1M"  # README.md
PROJECT_NAME = "1M Conversations About Care"
MODELS = {
    "Sonnet_5": "us.anthropic.claude-sonnet-5",
    "Opus_5_5": "us.anthropic.claude-opus-5-5",
}


def profile_name(short: str) -> str:
    return f"{short}_{PROJECT_CODE}"


def tagged_profiles(bedrock) -> dict[str, str]:
    """This project's profiles: name -> ARN."""
    pages = bedrock.get_paginator("list_inference_profiles").paginate(typeEquals="APPLICATION")
    found = {p["inferenceProfileName"]: p["inferenceProfileArn"] for page in pages for p in page["inferenceProfileSummaries"]}
    return {name: arn for name, arn in found.items() if name.endswith(PROJECT_CODE)}


def main():
    bedrock = boto3.client("bedrock", region_name=REGION)
    account = boto3.client("sts").get_caller_identity()["Account"]
    existing = tagged_profiles(bedrock)
    for short, model in MODELS.items():
        name = profile_name(short)
        if name not in existing:
            bedrock.create_inference_profile(
                inferenceProfileName=name,
                description="1MCC text coding",
                modelSource={"copyFrom": f"arn:aws:bedrock:{REGION}:{account}:inference-profile/{model}"},
                tags=[{"key": "Project-Code", "value": PROJECT_CODE}, {"key": "Project-Name", "value": PROJECT_NAME}],
            )
    for name, arn in tagged_profiles(bedrock).items():
        print(name, arn, bedrock.list_tags_for_resource(resourceARN=arn)["tags"])


if __name__ == "__main__":
    main()
