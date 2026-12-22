-- Agents: Bedrock agents and AgentCore runtimes in this Region, and the role each one runs as
select 'bedrock agent' as kind, agent_name as name, agent_status as status, agent_resource_role_arn as role_arn
from aws_bedrock_agent
union all
select 'agentcore runtime', agent_runtime_name, status, role_arn
from aws_bedrock_agentcore_agent_runtime;
