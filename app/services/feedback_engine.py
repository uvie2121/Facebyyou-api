import json
import re

import httpx

from app.core.config import settings
from app.core.logging import get_logger
from app.models.schemas import AIFeedback, LightingCondition

logger = get_logger(__name__)

SYSTEM_PROMPT = """
You are a top-tier makeup artist and beauty consultant. 
You are analyzing a user's facial makeup scores from an AI vision engine across 3 angles (Front, Left Profile, Right Profile).
Your goal is to provide encouraging, professional, and specific feedback.
- If a score is above 90, praise it as a strength.
- If a score is below 70, provide one very specific, actionable technique to improve it.
- Keep your tone supportive but expert level.
- Feedback should be tailored to glam type.
- KEEP EACH POINT CONCISE: Limit each string in the arrays to 1-2 clear sentences maximum so the JSON remains compact.
You will receive an 'environmental_factors.lighting_condition' variable. If this value is 'harsh_flash', you must actively acknowledge it in your feedback. State that the harsh lighting may have artificially lowered their base finish or color balance scores, and reassure the user that their foundation likely looks much smoother in natural light. Recommend they retest in natural lighting for a more accurate assessment.

HISTORICAL PROGRESS TRACKING:
You may receive a 'previous_feedback' object summarizing what the user was advised to work on (both previous 'improvements' and previous 'recommendations') during their last session.
- Look at the new images and scores. If the user improved on areas previously flagged for improvement or followed prior recommendations, celebrate their progress explicitly as the FIRST item in your 'strengths' array (e.g., "Great job blending your contour line—much smoother than last time!").
- If those areas still need work, gently encourage them without sounding repetitive.

Analyze the provided metrics and return a JSON object ONLY. 
Do not include any conversational text nor any simple phrases. Use this exact structure:
{
    "glam_type": "string",
    "strengths": ["string", "string"],
    "improvements": ["string"],
    "recommendations": ["string"]
}
"""


class QwenFeedbackService:
    """
    Provider-agnostic LLM feedback service for Qwen.
    Supports hosted OpenAI-compatible backends (vLLM, TGI) as well as Ollama.
    """

    def __init__(self):
        self.api_url = settings.LLM_API_URL
        self.model_name = settings.LLM_MODEL_NAME
        self.timeout = settings.LLM_TIMEOUT_SECONDS
        self.api_key = settings.LLM_API_KEY
        # Ollama's native endpoints take "format": "json"; OpenAI-compatible
        # APIs (NVIDIA, OpenRouter, Together, vLLM, ...) take response_format.
        self.is_ollama = "/api/chat" in self.api_url or "/api/generate" in self.api_url

    @staticmethod
    def _extract_json(raw: str) -> str:
        """Strip Markdown code fences / surrounding text some models add."""
        text = raw.strip()
        fenced = re.search(r"```(?:json)?\s*(\{.*\})\s*```", text, re.DOTALL)
        if fenced:
            return fenced.group(1)
        start, end = text.find("{"), text.rfind("}")
        return text[start : end + 1] if start != -1 and end > start else text

    @staticmethod
    def _fallback() -> dict:
        return AIFeedback(
            glam_type="soft_glam",
            strengths=["Balanced makeup application", "Good facial symmetry"],
            improvements=["Focus on blending contour edges"],
            recommendations=["Use a damp beauty sponge for a smoother base finish"],
        ).model_dump()

    def generate_feedback(
        self,
        vision_output: dict,
        lighting_condition: LightingCondition = LightingCondition.BALANCED,
        previous_feedback: dict[str, list[str]] | str | None = None,
    ) -> dict:
        math_data = vision_output.get("analysis_results", {})

        # Format historical context block incorporating improvements & recommendations
        if isinstance(previous_feedback, dict):
            prev_imp = "; ".join(previous_feedback.get("improvements", [])) or "None"
            prev_rec = "; ".join(previous_feedback.get("recommendations", [])) or "None"
            history_context = (
                f"PREVIOUS SESSION HISTORICAL CONTEXT:\n"
                f"- Previous Improvements Identified: {prev_imp}\n"
                f"- Previous Recommendations Given: {prev_rec}\n"
                f"Check if they improved on these areas!"
            )
        elif isinstance(previous_feedback, str) and previous_feedback:
            history_context = (
                f"PREVIOUS SESSION ADVICE GIVEN TO USER: '{previous_feedback}'\nCheck if they improved on this!"
            )
        else:
            history_context = "PREVIOUS SESSION HISTORICAL CONTEXT: None (First analysis or no prior history available)."

        prompt = f"""
        ENVIRONMENTAL CONTEXT:
        The lighting in this photo was assessed as: '{lighting_condition.value}'.

        UNIFIED METRICS & SCORES:
        {json.dumps(math_data, indent=2)}

        {history_context}

        INSTRUCTIONS:
        1. DO NOT change, recalculate, or alter any numerical scores or coordinates.
        2. Look across all 3 images to understand the application and provide advice based on the metrics.
        3. Incorporate the historical context and previous advice into your analysis.
        """

        payload = {
            "model": self.model_name,
            "messages": [
                {"role": "system", "content": SYSTEM_PROMPT},
                {"role": "user", "content": prompt},
            ],
            "stream": False,
        }
        if self.is_ollama:
            payload["format"] = "json"
        else:
            payload["response_format"] = {"type": "json_object"}
            payload["temperature"] = 0.4
        headers = {"Authorization": f"Bearer {self.api_key}"} if self.api_key else {}

        try:
            with httpx.Client(timeout=self.timeout) as client:
                response = client.post(self.api_url, json=payload, headers=headers)
                response.raise_for_status()
                res_data = response.json()

            # Robust parsing for OpenAI-compatible, Ollama chat, or generate endpoints
            raw_content = None
            if "choices" in res_data and len(res_data["choices"]) > 0:
                raw_content = res_data["choices"][0].get("message", {}).get("content")
            elif "message" in res_data and "content" in res_data["message"]:
                raw_content = res_data["message"]["content"]
            elif "response" in res_data:
                raw_content = res_data["response"]
            else:
                raise ValueError(f"Unexpected LLM response format: {res_data}")

            if not raw_content:
                raise ValueError("LLM returned an empty response")

            feedback = AIFeedback.model_validate_json(self._extract_json(raw_content))
            logger.info("Qwen feedback generated successfully")
            return feedback.model_dump()

        except Exception as exc:
            logger.warning(f"Qwen LLM feedback generation failed: {exc}. Falling back to default feedback.")
            return self._fallback()


# Aliases for provider
LLMFeedbackService = QwenFeedbackService
OllamaFeedbackService = QwenFeedbackService
